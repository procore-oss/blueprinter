# frozen_string_literal: true

require 'blueprinter/v2/compiler/source'

module Blueprinter
  module V2
    #
    # Generates the Ruby source for a Blueprint's `_serialize` method.
    #
    # Everything a field's behavior depends on -- a condition, a default, `exclude_if_nil`, a formatter, a field
    # hook, whether it's an association -- is settled when the Blueprint is evaluated. Rather than re-testing all
    # of that for every field of every object, each field is compiled down to only the steps it actually uses.
    #
    # This runs once per Blueprint, and nothing can change a field afterward: `around_blueprint_eval` is an eval
    # hook that has already run by this point.
    #
    # == Reading this class
    #
    # {#compile_field} lists the steps a field goes through, in the order they happen at render time. Each step is
    # a method below that emits nothing at all when the field doesn't use it, so a plain field compiles to a single
    # read and a field with a condition, a default and a formatter compiles to four lines.
    #
    # == Hash and object inputs
    #
    # A field reads a Hash by key and any other object by method. Rather than test which `object` is in every
    # field, the body is emitted twice, once per kind of input, behind a single `object.is_a?(Hash)`. That doubles
    # the generated source but not the work done per object. On the object side, a source that's a plain method
    # name is called directly (`object.name`) rather than through `public_send`. On both sides, the leading run
    # of plain fields is built as one Hash literal.
    #
    #   # fields :id, :name
    #   if object.is_a?(Hash)
    #     result = { :id => (object.key?(:id) ? object[:id] : object["id"]), :name => ... }
    #     result
    #   else
    #     result = { :id => object.id, :name => object.name }
    #     result
    #   end
    #
    # The steps emit through a {Source}, which handles indentation and `end` keywords. The only strings the steps
    # build themselves are *expressions*, and each of those has its own `_expr` method.
    #
    # == Values that aren't literals
    #
    # Procs, Blueprint classes and the formatter can't be written as Ruby literals, so they're collected into
    # {Compiled#constants} and referenced as `c[0]`, `c[1]`. Field names and sources *are* emitted as literals, via
    # `inspect`, so that each read is a send to a literal Symbol.
    #
    # Read {Compiled#source} to see what a Blueprint compiled to; it's also what backtraces point at.
    #
    # rubocop:disable-next Metrics/ClassLength
    # @!visibility private
    class Compiler
      # @!attribute [r] source
      #   @return [String] Ruby source defining `_serialize`; see {Compiler#compile} for its arguments
      # @!attribute [r] constants
      #   @return [Array] Values the source refers to as `c[n]`
      # @!attribute [r] filename
      #   @return [String] What to tell `eval`, so backtraces name the Blueprint
      Compiled = Struct.new(:source, :constants, :filename)

      SIGNAL = '::Blueprinter::V2::Serializer::SIGNAL'
      SIG_SKIP = '::Blueprinter::V2::Serializer::SIG_SKIP'
      PARENT = '::Blueprinter::V2::Context::Parent'

      # The value being worked on, and whether it came from a `default`
      VALUE = '_v'
      DEFAULTED = '_d'

      # Method names that can be called as `object.name`
      CALLABLE_METHOD = /\A[a-z_][a-zA-Z0-9_]*[?!]?\z/

      # @param blueprint_class [Class]
      # @param formatter [Blueprinter::V2::Formatter]
      # @param hooks [Blueprinter::Hooks]
      # @param field_hooks [Hash<Symbol, Symbol | nil>] Field hook name by field type, if one is registered
      def initialize(blueprint_class:, formatter:, hooks:, field_hooks:)
        @blueprint_class = blueprint_class
        @formatter = formatter.any? ? formatter : nil
        @hooks = hooks
        @field_hooks = field_hooks
        @constants = []
        @const_index = {}
      end

      # Generates `_serialize(config, object, instances, store, depth, ctx, _p)`:
      #
      # - `config` - the {Blueprinter::V2::Serializer::Config} for this Blueprint in this render
      # - `object` - the object to serialize
      # - `instances`, `store`, `depth` - handed on to associations
      # - `ctx` - the field context, or nil when no field needs one
      # - `_p` - the {Blueprinter::V2::Context::Parent} to hand to associations, or nil to allocate one on first
      #   use. A collection passes one in so that all of its objects share it.
      #
      # The arguments are positional, rather than keywords or a Struct, because this runs for every object and
      # positional arguments allocate nothing.
      #
      # @param fields [Array<Blueprinter::V2::Fields::Field>]
      # @return [Blueprinter::V2::Compiler::Compiled]
      def compile(fields)
        code = Source.new
        code.open 'def _serialize(config, object, instances, store, depth, ctx, _p)' do
          code.assign 'c', '@compiled_constants'
          code.line 'ctx.object = object if ctx'
          if fields.any? { |field| reads_object?(field) }
            code.if_else('object.is_a?(Hash)',
                         -> { compile_body(fields, code, :hash) },
                         -> { compile_body(fields, code, :object) })
          else
            compile_body(fields, code, nil)
          end
        end
        Compiled.new(code.to_s, @constants.freeze, "(blueprinter)#{@blueprint_class}")
      end

      private

      # Emits the fields for one kind of input. A read off a Hash and a read off any other object are different
      # code, and testing which one `object` is once, rather than in every field, is what lets each branch read
      # each field in one step.
      #
      # @param input [Symbol, nil] `:hash` or `:object`, or nil when no field reads off the object
      def compile_body(fields, code, input)
        @input = input
        leading = fields.take_while { |field| bare_read?(field) }
        literal_fields leading, code
        fields.drop(leading.size).each { |field| compile_field field, code }
        code.line 'result'
      ensure
        @input = nil
      end

      # Builds the result with a Hash literal holding the leading bare reads, which is cheaper than writing them
      # one at a time. Only the leading ones, so that keys stay in field order.
      def literal_fields(fields, code)
        pairs = fields.map { |field| "#{field.name.inspect} => #{value_expr field}" }
        code.assign 'result', pairs.empty? ? '{}' : "{ #{pairs.join(', ')} }"
      end

      #
      # What a field does, in the order it happens
      #

      def compile_field(field, code)
        return write_bare_read(field, code) if bare_read?(field)

        # Conditions can read `ctx.field`, so it's set before them rather than inside them
        code.line "ctx.field = #{const field} if ctx"
        code.if_ condition_expr(field) do
          code.assign DEFAULTED, 'false' if track_defaulted?(field)
          read_value field, code
          # A field hook may have called `skip!`, which abandons the field entirely
          code.unless_ skipped_expr(field) do
            apply_format field, code
            serialize_association field, code
            write_result field, code
          end
        end
      end

      # The common case: no condition, default, formatter, hook, block or `exclude_if_nil`. Just a read and a
      # write, with no temporary in between.
      # rubocop:disable-next Metrics/CyclomaticComplexity
      def bare_read?(field)
        field._if.nil? && field._unless.nil? && !field._has_default && !field._exclude_if_nil &&
          field.block.nil? && @field_hooks[field.type].nil? && @formatter.nil? && !field.association?
      end

      def write_bare_read(field, code)
        code.assign "result[#{field.name.inspect}]", value_expr(field)
      end

      # Reads the field's value into `_v`, with any `default` applied. When a field hook is registered the whole
      # thing runs inside it, so the hook sees the defaulted value and may call `skip!`.
      def read_value(field, code)
        hook = @field_hooks[field.type]
        return read_and_default(field, code) unless hook

        code.open "#{VALUE} = catch(#{SIGNAL}) do" do
          code.open "#{const @hooks}.around(#{hook.inspect}, ctx) do" do
            read_and_default field, code
            code.line VALUE
          end
        end
      end

      def read_and_default(field, code)
        code.assign VALUE, value_expr(field)
        return unless field._has_default

        code.if_ default_test_expr(field) do
          code.assign VALUE, default_value_expr(field)
          code.assign DEFAULTED, 'true' if track_defaulted?(field)
        end
      end

      # Formatters don't run on a nil value or on one that came from a `default`
      def apply_format(field, code)
        return if @formatter.nil? || field.association?

        code.line "#{VALUE} = #{const @formatter}.call(config.blueprint, #{VALUE}) unless #{untouched_expr field}"
      end

      # Hands an association's value to its Blueprint. A `default` is used as-is, not serialized.
      def serialize_association(field, code)
        return unless field.association?

        code.unless_ untouched_expr(field) do
          code.line "_p ||= #{PARENT}.new(#{const @blueprint_class})"
          code.line "_p.field = #{const field}"
          code.line '_p.object = object'
          # A field hook may have replaced the options for this association only, so hand those down and reset
          code.assign '_ao', 'ctx ? ctx.options : config.options'
          code.line 'ctx.options = config.options if ctx && !_ao.equal?(config.options)'
          code.assign VALUE, association_call_expr(field)
        end
      end

      # Writes `_v`, unless the field opted out of nils
      def write_result(field, code)
        guard = field._exclude_if_nil ? " unless #{VALUE}.nil?" : ''
        code.line "result[#{field.name.inspect}] = #{VALUE}#{guard}"
      end

      #
      # Expressions
      #

      # The field's raw value: its block, or a read off the object
      def value_expr(field)
        return "#{const field.block}.call(object, ctx)" if field.block

        key = field.source.inspect
        if @input == :hash
          "(object.key?(#{key}) ? object[#{key}] : object[#{field.source_str.inspect}])"
        elsif direct_call?(field)
          "object.#{field.source}"
        else
          "object.public_send(#{key})"
        end
      end

      # `if` and `unless` combined into one guard. `&&` short-circuits, so `unless` is only evaluated when `if`
      # passed, which is the order the uncompiled serializer used. Nil when the field has no conditions.
      def condition_expr(field)
        guards = []
        guards << callable_expr(field._if, 'ctx') if field._if
        guards << "!(#{callable_expr(field._unless, 'ctx')})" if field._unless
        guards.empty? ? nil : guards.join(' && ')
      end

      # True when a field hook abandoned the field. Nil when no hook is registered for this field type.
      def skipped_expr(field)
        @field_hooks[field.type] ? "#{VALUE} == #{SIG_SKIP}" : nil
      end

      # True when `_v` is nil or came from a `default`, i.e. nothing further should touch it
      def untouched_expr(field)
        track_defaulted?(field) ? "#{VALUE}.nil? || #{DEFAULTED}" : "#{VALUE}.nil?"
      end

      def default_test_expr(field)
        cond = field._default_if
        cond ? callable_expr(cond, "ctx, #{VALUE}") : "#{VALUE}.nil?"
      end

      def default_value_expr(field)
        default = field._default
        case default
        when Proc, Symbol then callable_expr(default, 'ctx')
        else const default
        end
      end

      def association_call_expr(field)
        "#{const field._serializer}.serialize(#{const field.blueprint}, #{VALUE}, _ao, parent: _p, " \
          'instances:, store:, depth: depth + 1)'
      end

      # A Proc is called; a Symbol is a method on the Blueprint instance
      def callable_expr(callable, args)
        if callable.is_a? Proc
          "#{const callable}.call(#{args})"
        else
          "ctx.blueprint.public_send(#{callable.inspect}, #{args})"
        end
      end

      #
      # Bookkeeping
      #

      # Whether the field's value is read off the object, rather than coming from a block
      def reads_object?(field) = field.block.nil?

      # Whether the source can be written as `object.source`, which is cheaper than `public_send`, notably under
      # YJIT. Both refuse private and protected methods and fall through to `method_missing`, so they behave the
      # same. Any name, keywords included, can follow a `.`; others, like `:"foo bar"` or `:name=`, use public_send.
      def direct_call?(field) = field.source.to_s.match?(CALLABLE_METHOD)

      # `_d` is only worth tracking when a later step treats a defaulted value differently
      def track_defaulted?(field)
        field._has_default && (field.association? || !@formatter.nil?)
      end

      # Adds a value the source can't express as a literal and returns the expression that reads it back
      def const(value)
        idx = @const_index[value.object_id] ||= begin
          @constants << value
          @constants.size - 1
        end
        "c[#{idx}]"
      end
    end
  end
end
