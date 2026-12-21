# frozen_string_literal: true

describe Blueprinter::V2::Compiler do
  # Field names and sources are interpolated into generated Ruby, so anything that can appear in a Symbol has to
  # survive the round trip without changing the meaning of the source.
  it 'serializes fields whose names and sources need escaping' do
    names = [:"foo bar", :"a\"b", :"a'b", :'a#{1 + 1}b', :"a\\b", :"a\nb", :end, :"", :"é", :"1abc"]
    blueprint = Class.new(Blueprinter::V2::Base) do
      names.each { |n| field n }
    end
    object = names.to_h { |n| [n, "value of #{n}"] }

    expect(blueprint.render_as_hash(object)).to eq(object)
  end

  it 'reads a renamed source whose name needs escaping' do
    blueprint = Class.new(Blueprinter::V2::Base) do
      field :safe, source: :"not safe"
    end

    expect(blueprint.render_as_hash({ "not safe": 'Foo' })).to eq({ safe: 'Foo' })
  end

  it 'reads from an object by method and from a Hash by key or String key' do
    blueprint = Class.new(Blueprinter::V2::Base) do
      field :name
    end
    struct = Struct.new(:name).new('Foo')

    expect(blueprint.render_as_hash(struct)).to eq({ name: 'Foo' })
    expect(blueprint.render_as_hash({ name: 'Foo' })).to eq({ name: 'Foo' })
    expect(blueprint.render_as_hash({ 'name' => 'Foo' })).to eq({ name: 'Foo' })
  end

  it 'exposes the generated source' do
    blueprint = Class.new(Blueprinter::V2::Base) do
      field :name
    end

    source = blueprint.serializer.compiled.source
    expect(source).to include 'def _serialize(config, object, instances, store, depth, ctx, _p)'
    expect(source).to include ':name => object.name'
  end

  it 'tests whether the object is a Hash once, not per field' do
    blueprint = Class.new(Blueprinter::V2::Base) do
      fields :a, :b
      field :c, exclude_if_nil: true
    end

    source = blueprint.serializer.compiled.source
    expect(source.scan('is_a?(Hash)').size).to eq 1
  end

  it 'does not test for a Hash when every field has a block' do
    blueprint = Class.new(Blueprinter::V2::Base) do
      field(:a) { |_obj, _ctx| 1 }
    end

    expect(blueprint.serializer.compiled.source).to_not include 'is_a?(Hash)'
    expect(blueprint.render_as_hash({})).to eq({ a: 1 })
  end

  it 'reads every kind of field from both a Hash and an object' do
    blueprint = Class.new(Blueprinter::V2::Base) do
      field :a
      field :b, exclude_if_nil: true
      field :c, default: 'dflt'
      field :d, if: ->(ctx) { ctx.object.is_a?(Hash) || ctx.object.d }
      field(:e) { |obj, _ctx| obj.is_a?(Hash) ? obj[:e] : obj.e }
    end
    expected = { a: 1, c: 'dflt', d: 4, e: 5 }

    expect(blueprint.render_as_hash({ a: 1, b: nil, c: nil, d: 4, e: 5 })).to eq expected
    expect(blueprint.render_as_hash(Struct.new(:a, :b, :c, :d, :e).new(1, nil, nil, 4, 5))).to eq expected
  end

  it 'calls plain method names directly and others with public_send' do
    names = %i[name valid? save! end _private_ish]
    odd = :"first name"
    blueprint = Class.new(Blueprinter::V2::Base) do
      fields(*names, odd)
    end
    klass = Class.new do
      [*names, odd].each { |n| define_method(n) { "value of #{n}" } }
    end

    source = blueprint.serializer.compiled.source
    names.each { |n| expect(source).to include "object.#{n}" }
    expect(source).to include 'object.public_send(:"first name")'
    expect(blueprint.render_as_hash(klass.new)).to eq([*names, odd].to_h { |n| [n, "value of #{n}"] })
  end

  it 'raises the same error as public_send for a private method' do
    blueprint = Class.new(Blueprinter::V2::Base) do
      field :secret
    end
    klass = Class.new do
      private

      def secret = 'shh'
    end

    expect { blueprint.render_as_hash(klass.new) }.to raise_error(NoMethodError, /private method/)
  end

  it 'falls through to method_missing for a direct call' do
    blueprint = Class.new(Blueprinter::V2::Base) do
      field :anything
    end
    klass = Class.new do
      def method_missing(name, *) = name == :anything ? 'missing' : super
      def respond_to_missing?(name, priv = false) = name == :anything || super
    end

    expect(blueprint.render_as_hash(klass.new)).to eq({ anything: 'missing' })
  end

  it 'keeps keys in field order when only the leading fields are built as a literal' do
    blueprint = Class.new(Blueprinter::V2::Base) do
      field :a
      field :b, exclude_if_nil: true
      field :c
    end

    source = blueprint.serializer.compiled.source
    expect(source).to include 'result = { :a => object.a }'
    expect(blueprint.render_as_hash({ a: 1, b: 2, c: 3 }).keys).to eq %i[a b c]
  end

  it 'names the Blueprint in backtraces from generated code' do
    blueprint = Class.new(Blueprinter::V2::Base) do
      self.blueprint_name = 'WidgetBlueprint'
      field(:name) { |_obj, _ctx| raise 'boom' }
    end

    blueprint.render_as_hash({})
  rescue RuntimeError => e
    expect(e.backtrace.join("\n")).to include '(blueprinter)WidgetBlueprint'
  end

  it 'gives a repeated value one constant slot' do
    shared = ->(_ctx) { true }
    blueprint = Class.new(Blueprinter::V2::Base) do
      field :a, if: shared
      field :b, if: shared
    end

    constants = blueprint.serializer.compiled.constants
    expect(constants.count { |v| v.equal?(shared) }).to eq 1
  end

  it 'emits nothing for options a field does not use' do
    blueprint = Class.new(Blueprinter::V2::Base) do
      field :name
    end

    source = blueprint.serializer.compiled.source
    expect(source).to_not include 'ctx.field'
    expect(source).to_not include 'catch'
    expect(source).to_not include '_d'
  end
end
