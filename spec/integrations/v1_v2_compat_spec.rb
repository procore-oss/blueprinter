# frozen_string_literal: true

describe 'V1/V2 Compatibility' do
  let(:full_input) do
    {
      name: 'Foo',
      desc: 'Bar',
      category: { name: 'Foo', description: 'Baz', extra: 'Zorp' },
      parts: [
        { name: 'Foo', description: 'Baz', extra: 'Zorp' },
        { name: 'Foo', description: 'Baz', extra: 'Zorp' }
      ]
    }
  end

  let(:nil_input) do
    { name: 'Foo', category: nil, parts: nil }
  end

  let(:empty_input) do
    { name: 'Foo', parts: [] }
  end

  context 'V1' do
    let(:blueprint) do
      test = self
      Class.new(Blueprinter::Base) do
        field :name
        association :category, blueprint: test.v2_blueprint
        association :parts, blueprint: test.v2_blueprint

        view :extra do
          association :category, blueprint: test.v2_blueprint, view: :extended
          association :parts, blueprint: test.v2_blueprint, view: :extended
        end
      end
    end

    let(:v2_blueprint) do
      Class.new(Blueprinter::V2::Base) do
        field :description

        view :extended do
          field :extra
        end
      end
    end

    context 'default views' do
      it 'should serialize V2 objects and collections' do
        res = blueprint.render_as_hash(full_input)
        expect(res).to eq({
          name: 'Foo',
          category: { description: 'Baz' },
          parts: [
            { description: 'Baz' },
            { description: 'Baz' }
          ]
        })
      end

      it 'should serialize V2 objects and collections to JSON' do
        res = blueprint.render(full_input)
        expect(res).to eq({
          category: { description: 'Baz' },
          name: 'Foo',
          parts: [
            { description: 'Baz' },
            { description: 'Baz' }
          ]
        }.to_json)
      end

      it 'should serialize a Struct as a V2 object' do
        struct = Struct.new(:name, :description, :extra)
        res = blueprint.render_as_hash(full_input.merge(category: struct.new('Foo', 'Baz', 'Zorp')))
        expect(res).to eq({
          name: 'Foo',
          category: { description: 'Baz' },
          parts: [
            { description: 'Baz' },
            { description: 'Baz' }
          ]
        })
      end

      it 'should serialize nil V2 objects and collections' do
        res = blueprint.render_as_hash(nil_input)
        expect(res).to eq({ name: 'Foo', category: nil, parts: nil })
      end

      it 'should serialize empty V2 collections' do
        res = blueprint.render_as_hash(empty_input)
        expect(res).to eq({ name: 'Foo', category: nil, parts: [] })
      end
    end

    context 'specified views' do
      it 'should serialize V1 objects and collections' do
        res = blueprint.render_as_hash(full_input, view: :extra)
        expect(res).to eq({
          name: 'Foo',
          category: { description: 'Baz', extra: 'Zorp' },
          parts: [
            { description: 'Baz', extra: 'Zorp' },
            { description: 'Baz', extra: 'Zorp' }
          ]
        })
      end
    end
  end

  context 'V2' do
    let(:blueprint) do
      test = self
      Class.new(Blueprinter::V2::Base) do
        field :name
        association :category, test.v1_blueprint
        association :parts, [test.v1_blueprint]

        view :extra do
          association :category, test.v1_blueprint[:extended]
          association :parts, [test.v1_blueprint[:extended]]
        end
      end
    end

    let(:v1_blueprint) do
      Class.new(Blueprinter::Base) do
        field :description

        view :extended do
          field :extra
        end
      end
    end

    context 'default views' do
      it 'should serialize V1 objects and collections' do
        res = blueprint.render(full_input).to_hash
        expect(res).to eq({
          name: 'Foo',
          category: { description: 'Baz' },
          parts: [
            { description: 'Baz' },
            { description: 'Baz' }
          ]
        })
      end

      it 'should serialize V1 objects and collections to JSON' do
        res = blueprint.render(full_input).to_json
        expect(res).to eq({
          name: 'Foo',
          category: { description: 'Baz' },
          parts: [
            { description: 'Baz' },
            { description: 'Baz' }
          ]
        }.to_json)
      end

      it 'should serialize nil V1 objects and collections' do
        res = blueprint.render(nil_input).to_hash
        expect(res).to eq({ name: 'Foo', category: nil, parts: nil })
      end

      it 'should serialize empty V1 collections' do
        res = blueprint.render(empty_input).to_hash
        expect(res).to eq({ name: 'Foo', category: nil, parts: [] })
      end
    end

    context 'specified views' do
      it 'should serialize V1 objects and collections' do
        res = blueprint[:extra].render(full_input).to_hash
        expect(res).to eq({
          name: 'Foo',
          category: { description: 'Baz', extra: 'Zorp' },
          parts: [
            { description: 'Baz', extra: 'Zorp' },
            { description: 'Baz', extra: 'Zorp' }
          ]
        })
      end
    end

    context 'V1 pre_render extensions' do
      after { Blueprinter.configure { |config| config.extensions = [] } }

      it 'runs an extension appended after the first render' do
        blueprint.render(full_input).to_hash
        late = Class.new(Blueprinter::Extension) do
          def pre_render(object, _blueprint, _view, _options) = object.is_a?(Hash) ? object.merge(description: 'Late') : object
        end
        Blueprinter.configure { |config| config.extensions << late.new }
        expect(blueprint.render(full_input).to_hash[:category]).to eq({ description: 'Late' })
      end
    end
  end

  context 'instance cache' do
    let(:blueprints) do
      blueprints = {}
      blueprints[:barprint] = Class.new(Blueprinter::V2::Base) do
        bp = blueprints
        set :exclude_if_nil, true
        field :name do |obj, ctx|
          "#{obj[:name]} - #{ctx.options[:tag]}"
        end
        view :extended do
          association :foo, bp[:fooprint][:extended]
        end
      end
      blueprints[:fooprint] = Class.new(Blueprinter::Base) do
        bp = blueprints
        field :name do |obj, opts|
          "#{obj[:name]} - #{opts[:tag]}"
        end
        view :extended do
          association :bar1, blueprint: bp[:barprint], view: :extended
          association :bar2, blueprint: bp[:barprint], view: :extended
        end
      end
      blueprints
    end

    let(:instances) do
      Blueprinter::V2::InstanceCache.new.tap do |instances|
        def instances.blueprints = @instances
      end
    end

    it 'should use the same V2 Blueprint instances through V1' do
      barprint = blueprints[:barprint][:extended]
      res = barprint.serializer.object({
        name: 'Bar 1',
        foo: {
          name: 'Foo 1',
          bar1: { name: 'Bar 2' },
          bar2: { name: 'Bar 2' }
        }
      }, { tag: 'X' }, instances:, store: {}, depth: 1)

      expect(res).to eq({
        name: 'Bar 1 - X',
        foo: {
          name: 'Foo 1 - X',
          bar1: { name: 'Bar 2 - X' },
          bar2: { name: 'Bar 2 - X' }
        }
      })
      expect(instances.blueprints[barprint]).to be_a barprint
    end

    it 'should use the same V2 Blueprint instances from V1' do
      expect(Blueprinter::V2::InstanceCache).to receive(:new).once.and_return(instances)
      def instances.blueprints = @instances
      def instances.blueprint_calls = @blueprint_calls ||= {}
      def instances.blueprint(klass)
        blueprint_calls[klass] ||= 0
        blueprint_calls[klass] += 1
        super
      end

      res = blueprints[:fooprint].render_as_hash({
        name: 'Foo 1',
        bar1: {
          name: 'Bar 1',
          foo: {
            name: 'Foo 2',
            bar1: { name: 'Bar 3' },
            bar2: { name: 'Bar 4' },
          }
        },
        bar2: {
          name: 'Bar 2',
          foo: {
            name: 'Foo 3',
            bar1: { name: 'Bar 5' },
            bar2: { name: 'Bar 6' },
          }
        }
      }, {
        view: :extended,
        tag: 'X'
      })

      barprint = blueprints[:barprint][:extended]
      expect(instances.blueprints[barprint]).to be_a barprint
      expect(instances.blueprint_calls[barprint]).to eq 2
    end
  end
end
