# frozen_string_literal: true

describe Blueprinter::Hooks do
  let(:sig) { Blueprinter::V2::Serializer::SIGNAL }
  let(:skip_field) { Blueprinter::V2::Serializer::SIG_SKIP }
  let(:blueprint) do
    Class.new(Blueprinter::V2::Base) do
      fields :name, :description
    end
  end
  let(:serializer) { blueprint.serializer }
  let(:field) { Blueprinter::V2::Fields::Field.new(name: :foo, source: :foo) }
  let(:object) { { foo: 'Foo' } }
  let(:object_ctx) { Blueprinter::V2::Context::Object }
  let(:field_ctx) { Blueprinter::V2::Context::Field }
  let(:instances) { Blueprinter::V2::InstanceCache.new }
  let(:ext1) do
    Class.new(Blueprinter::Extension) do
      attr_reader :log

      def initialize
        @log = []
        around_blueprint_init :init
        around_serialize_object :serialize
      end

      def init(ctx)
        ctx.fields = ctx.blueprint.class.reflections[:default].ordered
        yield ctx
      end

      def serialize(context)
        res = yield context
        res[:n] += 1 if res[:n]
        res
      end
    end
  end
  let(:ext2) do
    Class.new(Blueprinter::Extension) do
      attr_reader :log

      def initialize
        @log = []
        around_blueprint_init :init
      end

      def init(ctx)
        log << 'around_blueprint_init'
        ctx.fields = ctx.blueprint.class.reflections[:default].ordered.reverse
        yield ctx
      end
    end
  end

  context 'finalizing extensions' do
    it 'rejects a method named after a hook instead of registering it' do
      ext = Class.new(Blueprinter::Extension) do
        def around_result(ctx) = yield(ctx)
      end
      expect { described_class.new [ext.new] }
        .to raise_error(Blueprinter::Errors::ExtensionHook, /defines a method named `around_result`/)
    end

    it 'rejects a private hook method' do
      ext = Class.new(Blueprinter::Extension) do
        def initialize = around_result :result

        private

        def result(ctx) = yield(ctx)
      end
      expect { ext.new }.to raise_error(ArgumentError, /must name a public method/)
    end

    it 'rejects a missing hook method' do
      ext = Class.new(Blueprinter::Extension) do
        def initialize = around_result :typo
      end
      expect { ext.new }.to raise_error(ArgumentError, /:typo must name a public method/)
    end
  end

  it 'freezes the hook list for each hook' do
    hooks = described_class.new [ext1.new]
    expect(hooks[:around_serialize_object]).to be_frozen
  end

  context '#registered?' do
    it 'knows whether it contains certain hooks' do
      hooks = described_class.new [ext1.new, ext2.new]
      expect(hooks.registered? :around_serialize_object).to be true
      expect(hooks.registered? :around_blueprint_init).to be true
      expect(hooks.registered? :around_result).to be false
    end
  end

  context '#around' do
    let(:ext_a) do
      Class.new(Blueprinter::Extension) do
        def initialize(log)
          @log = log
          around_serialize_object :serialize
        end

        def serialize(ctx)
          @log << "A: #{ctx.object[:n]}"
          ctx.object = { n: ctx.object[:n] + 1 }
          res = yield ctx
          @log << "A END"
          res
        end
      end
    end

    let(:ext_b) do
      Class.new(ext_a) do
        def initialize(*args)
          super
          around_serialize_object :serialize
        end

        def serialize(ctx)
          @log << "B: #{ctx.object[:n]}"
          ctx.object = { n: ctx.object[:n] + 1 }
          res = yield ctx
          @log << "B END"
          res
        end
      end
    end

    let(:ext_c) do
      Class.new(ext_a) do
        def initialize(*args)
          super
          around_serialize_object :serialize
        end

        def serialize(ctx)
          @log << "C: #{ctx.object[:n]}"
          ctx.object = { n: ctx.object[:n] + 1 }
          res = yield ctx
          @log << "C END"
          res
        end
      end
    end

    let(:cache_ext) do
      Class.new(ext_a) do
        def initialize(*args)
          super
          around_serialize_object :serialize
        end

        def serialize(ctx)
          @log << "Cache: #{ctx.object[:n]}"
          res =  { n: 42 }
          @log << "Cache END"
          res
        end
      end
    end

    it 'runs nested hooks' do
      log = []
      extensions = [ext_a.new(log), ext_b.new(log), ext_c.new(log)]
      ctx = object_ctx.new(blueprint.new, serializer.default_fields, {}, { n: 0 })
      hooks = described_class.new extensions
      res = hooks.around(:around_serialize_object, ctx) do |ctx|
        log << 'INNER'
        ctx.object
      end
      expect(log).to eq ['A: 0', 'B: 1', 'C: 2', 'INNER', 'C END', 'B END', 'A END']
      expect(res).to eq({ n: 3 })
    end

    it 'runs with no hooks' do
      log = []
      extensions = []
      ctx = object_ctx.new(blueprint.new, serializer.default_fields, {}, { n: 0 })
      hooks = described_class.new extensions
      res = hooks.around(:around_serialize_object, ctx) do |ctx|
        log << 'INNER'
        ctx.object
      end
      expect(log).to eq ['INNER']
      expect(res).to eq({ n: 0 })
    end

    it 'returns early when not yielding' do
      log = []
      extensions = [ext_a.new(log), ext_b.new(log), cache_ext.new(log), ext_c.new(log)]
      ctx = object_ctx.new(blueprint.new, serializer.default_fields, {}, { n: 0 })
      hooks = described_class.new extensions
      res = hooks.around(:around_serialize_object, ctx) do |ctx|
        log << 'INNER'
        ctx.object
      end
      expect(log).to eq ['A: 0', 'B: 1', 'Cache: 2', 'Cache END', 'B END', 'A END']
      expect(res).to eq({ n: 42 })
    end

    it 'bypasses parent hooks with a skip in a nested hook' do
      log = []
      ext = Class.new(Blueprinter::Extension) do
        def initialize = around_serialize_object :serialize
        def serialize(_ctx) = skip!
      end
      extensions = [ext_a.new(log), ext_b.new(log), ext.new, ext_c.new(log)]
      ctx = object_ctx.new(blueprint.new, serializer.default_fields, {}, { n: 0 })
      hooks = described_class.new extensions
      res = catch Blueprinter::V2::Serializer::SIGNAL do
        hooks.around(:around_serialize_object, ctx) do |ctx|
          log << 'INNER'
        end
      end
      expect(log).to eq ['A: 0', 'B: 1']
      expect(res).to be skip_field
    end

    it 'bypasses parent hooks with a skip in inner block' do
      log = []
      extensions = [ext_a.new(log), ext_b.new(log), ext_c.new(log)]
      ctx = object_ctx.new(blueprint.new, serializer.default_fields, {}, { n: 0 })
      hooks = described_class.new extensions
      res = catch Blueprinter::V2::Serializer::SIGNAL do
        hooks.around(:around_serialize_object, ctx) do |ctx|
          log << 'INNER'
          throw sig, skip_field
        end
      end
      expect(log).to eq ['A: 0', 'B: 1', 'C: 2', 'INNER']
      expect(res).to be skip_field
    end

    it 'requires that the yielded arg is the same class as the method arg' do
      ext = Class.new(Blueprinter::Extension) do
        def initialize = around_serialize_object :serialize
        def serialize(_ctx) = yield "oops"
      end

      ctx = object_ctx.new(blueprint.new, serializer.default_fields, {}, { n: 0 })
      hooks = described_class.new [ext.new]
      expect do
        hooks.around(:around_serialize_object, ctx, &:object)
      end.to raise_error(Blueprinter::Errors::ExtensionHook, /should yield `#{object_ctx}` but yielded `/)
    end
  end

  context '#around_hook' do
    let(:ext1) do
      Class.new(Blueprinter::Extension) do
        def initialize(log)
          @log = log
          around_serialize_object :serialize
          around_hook :hook
        end

        def serialize(ctx)
          @log << 'around_serialize_object: A'
          res = yield ctx
          @log << 'around_serialize_object: B'
          res
        end

        def hook(ctx)
          @log << "around_hook(#{ctx.extension.class.name}##{ctx.hook}): A"
          yield
          @log << "around_hook(#{ctx.extension.class.name}##{ctx.hook}): B"
        end
      end
    end

    it 'is called around other extension hooks' do
      log = []
      hooks = described_class.new [ext1.new(log)]

      ctx = object_ctx.new(blueprint.new, serializer.default_fields, {}, object)
      res = hooks.around(:around_serialize_object, ctx) do |ctx|
        log << 'INNER'
        ctx.object
      end

      expect(log).to eq [
        "around_hook(#{ext1.name}#around_serialize_object): A",
        'around_serialize_object: A',
        'INNER',
        'around_serialize_object: B',
        "around_hook(#{ext1.name}#around_serialize_object): B"
      ]
      expect(res).to eq({ foo: 'Foo' })
    end

    it 'is skipped for hidden extensions' do
      ext1.class_eval { def hidden? = true }
      log = []
      ctx = field_ctx.new(blueprint.new, serializer.default_fields, {}, { foo: 'Foo' }, field, 42)
      hooks = described_class.new [ext1.new(log)]

      res = hooks.around(:around_serialize_object, ctx) do |ctx|
        log << 'INNER'
        ctx.object
      end
      expect(log).to eq [
        'around_serialize_object: A',
        'INNER',
        'around_serialize_object: B',
      ]
      expect(res).to eq({ foo: 'Foo' })
    end

    it 'must yield' do
      ext = Class.new(Blueprinter::Extension) do
        def initialize = around_hook :hook
        def hook(ctx) = nil
      end
      log = []
      ctx = field_ctx.new(blueprint.new, serializer.default_fields, {}, {}, { foo: 'Foo' }, field, 42)
      hooks = described_class.new [ext1.new(log), ext.new]

      expect do
        hooks.around(:around_serialize_object, ctx, &:object)
      end.to raise_error(Blueprinter::Errors::ExtensionHook, /did not yield/)
    end

    it 'raises errors that rescue Blueprinter::BlueprinterError catches' do
      ext = Class.new(Blueprinter::Extension) do
        def initialize = around_hook :hook
        def hook(ctx) = nil
      end
      ctx = field_ctx.new(blueprint.new, serializer.default_fields, {}, {}, { foo: 'Foo' }, field, 42)
      hooks = described_class.new [ext1.new([]), ext.new]

      expect do
        hooks.around(:around_serialize_object, ctx, &:object)
      end.to raise_error(Blueprinter::BlueprinterError, /did not yield/)
    end

    it 'keeps each around_hook context intact after nested hooks run' do
      log = []
      inner_ext = Class.new(Blueprinter::Extension) do
        def initialize
          around_serialize_object :obj
          around_field_value :value
        end

        def obj(ctx) = yield(ctx)
        def value(ctx) = yield(ctx)
      end
      hook_ext = Class.new(Blueprinter::Extension) do
        define_method(:initialize) { around_hook :hook }
        define_method(:hook) do |ctx, &blk|
          before = ctx.hook
          blk.call
          log << [before, ctx.hook]
        end
      end
      bp = Class.new(Blueprinter::V2::Base) do
        add inner_ext.new, hook_ext.new
        field :name
      end

      bp.render({ name: 'Foo' }).to_hash
      expect(log).to eq [%i[around_field_value around_field_value], %i[around_serialize_object around_serialize_object]]
    end

    it 'keeps each around_hook context intact when a nested hook raises' do
      log = []
      inner_ext = Class.new(Blueprinter::Extension) do
        def initialize
          around_serialize_object :obj
          around_field_value :value
        end

        def obj(ctx) = yield(ctx)
        def value(_ctx) = raise('boom')
      end
      hook_ext = Class.new(Blueprinter::Extension) do
        define_method(:initialize) { around_hook :hook }
        define_method(:hook) do |ctx, &blk|
          before = ctx.hook
          blk.call
        rescue StandardError
          log << [before, ctx.hook]
          raise
        end
      end
      bp = Class.new(Blueprinter::V2::Base) do
        add inner_ext.new, hook_ext.new
        field :name
      end

      expect { bp.render({ name: 'Foo' }).to_hash }.to raise_error(RuntimeError, 'boom')
      expect(log).to eq [%i[around_field_value around_field_value], %i[around_serialize_object around_serialize_object]]
    end

    it 'wraps around_result hooks' do
      log = []
      result_ext = Class.new(Blueprinter::Extension) do
        def initialize = around_result :result
        def result(ctx) = yield(ctx)
      end
      hook_ext = Class.new(Blueprinter::Extension) do
        define_method(:initialize) { around_hook :hook }
        define_method(:hook) do |ctx, &blk|
          log << [ctx.hook, ctx.depth]
          blk.call
        end
      end
      bp = Class.new(Blueprinter::V2::Base) do
        add result_ext.new, hook_ext.new
        field :name
      end

      expect(bp.render({ name: 'Foo' }).to_hash).to eq({ name: 'Foo' })
      expect(log).to eq [[:around_result, 1]]
    end
  end
end
