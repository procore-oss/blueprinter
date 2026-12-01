# frozen_string_literal: true

module Blueprinter
  module V2
    # Structs passed to if/unless/default Procs, field definition blocks, and extension hooks.
    module Context
      #
      # A Blueprint or view being evaluated. Passed to `around_blueprint_init` hooks.
      #
      # Unlike the render contexts there is no object, no `render` options, and no Blueprint instance. This runs once,
      # when the Blueprint class is evaluated, so whatever it decides is baked into the Blueprint and costs nothing at
      # render time.
      #
      # @!attribute [r] blueprint
      #   @return [Class] The Blueprint or view class being evaluated
      # @!attribute [rw] fields
      #   @return [Array<Blueprinter::V2::Fields::Configurable>] The fields to serialize, in the order they'll be
      #           serialized
      # @!attribute [r] options
      #   @return [Hash] Options set on the Blueprint or view. You may modify this Hash.
      #
      Init = Struct.new(:blueprint, :fields, :options) do
        (members - %i[fields]).each do |attr|
          remove_method("#{attr}=")
          define_method("#{attr}=") { |_| raise BlueprinterError, "Context field `#{attr}` is immutable" }
        end
      end

      #
      # The extension hook currently being called.
      #
      # For `around_blueprint_init`, `blueprint`, `fields`, and `options` are those of {Context::Init}: the Blueprint
      # class, its configurable fields, and its own options.
      #
      # @!attribute [r] blueprint
      #   @return [Blueprinter::V2::Base] Instance of the outer Blueprint class
      # @!attribute [r] fields
      #   @return [Array<Blueprinter::V2::Fields::Field>] All fields that will be serialized
      # @!attribute [r] options
      #   @return [Hash] Options passed to `render` (frozen)
      # @!attribute [r] extension
      #   @return [Blueprinter::Extension] Instance of the extension running
      # @!attribute [r] hook
      #   @return [Symbol] Name of the hook being called
      # @!attribute [r] target
      #   @return [Symbol] Name of the extension method being called
      # @!attribute [r] store
      #   @return [Hash, nil] Arbitrary store available for this render (nil for `around_blueprint_init`)
      # @!attribute [r] depth
      #   @return [Integer, nil] Blueprint depth, 1-indexed (nil for `around_blueprint_init`)
      #
      Hook = Struct.new(:blueprint, :fields, :options, :extension, :hook, :target, :store, :depth)

      #
      # The object or collection currently being serialized.
      #
      # @!attribute [r] blueprint
      #   @return [Blueprinter::V2::Base] Instance of the current Blueprint class
      # @!attribute [r] fields
      #   @return [Array<Blueprinter::V2::Fields::Field>] All fields that will be serialized
      # @!attribute [rw] options
      #   @return [Hash] Options passed to `render` (frozen but can be replaced)
      # @!attribute [rw] object
      #   @return [Object] The object or collection that's currently being serialized. Can be replaced.
      # @!attribute [r] parent
      #   @return [Blueprinter::V2::Context::Parent] Information about the parent, if any
      # @!attribute [r] store
      #   @return [Hash] Arbitrary store available for this render
      # @!attribute [r] depth
      #   @return [Integer] Blueprint depth (1-indexed)
      #
      Object = Struct.new(:blueprint, :fields, :options, :object, :parent, :store, :depth) do
        (members - %i[object options]).each do |attr|
          remove_method("#{attr}=")
          define_method("#{attr}=") { |_| raise BlueprinterError, "Context field `#{attr}` is immutable" }
        end
      end

      #
      # The parent blueprint, field, and object.
      #
      # @!attribute [r] blueprint
      #   @return [Blueprinter::V2::Base] The parent's Blueprint instance
      # @!attribute [r] field
      #   @return [Blueprinter::V2::Fields::Field] The parent field
      # @!attribute [r] object
      #   @return [Object] The parent object
      #
      Parent = Struct.new(:blueprint, :field, :object) do
        (members - %i[field object]).each do |attr|
          remove_method("#{attr}=")
          define_method("#{attr}=") { |_| raise BlueprinterError, "Parent field `#{attr}` is immutable" }
        end
      end

      #
      # The field currently being serialized.
      #
      # @!attribute [r] blueprint
      #   @return [Blueprinter::V2::Base] Instance of the current Blueprint class
      # @!attribute [r] fields
      #   @return [Array<Blueprinter::V2::Fields::Field>] All fields that will be serialized
      # @!attribute [rw] options
      #   @return [Hash] Options passed to `render` (frozen but can be replaced). If an object/collection field hook
      #           replaces it, the new options are used for that association and everything nested beneath it only.
      # @!attribute [r] object
      #   @return [Object] The object or collection that's currently being serialized
      # @!attribute [r] field
      #   @return [Blueprinter::V2::Fields::Field] The field that's currently being evaluated
      # @!attribute [r] store
      #   @return [Hash] Arbitrary store available for this render
      # @!attribute [r] depth
      #   @return [Integer] Blueprint depth (1-indexed)
      #
      Field = Struct.new(:blueprint, :fields, :options, :object, :field, :store, :depth) do
        (members - %i[field object options]).each do |attr|
          remove_method("#{attr}=")
          define_method("#{attr}=") { |_| raise BlueprinterError, "Context field `#{attr}` is immutable" }
        end
      end

      #
      # A serialized object/collection. This may be the outer object/collection or a nested one.
      #
      # @!attribute [rw] blueprint
      #   @return [Blueprinter::V2::Base] Instance of the current Blueprint class. If replaced, the render is aborted and a
      #           new one begun.
      # @!attribute [r] fields
      #   @return [Array<Blueprinter::V2::Fields::Field>] All fields that were serialized
      # @!attribute [rw] options
      #   @return [Hash] Options passed to `render`. Can be modified.
      # @!attribute [rw] object
      #   @return [Object] The object or collection that's currently being serialized. Can be replaced.
      # @!attribute [rw] format
      #   @return [Symbol] Requested format of result. Can be replaced.
      # @!attribute [r] store
      #   @return [Hash] Arbitrary store available for this render
      #
      Result = Struct.new(:blueprint, :fields, :options, :object, :format, :store) do
        (members - %i[blueprint options object format]).each do |attr|
          remove_method("#{attr}=")
          define_method("#{attr}=") { |_| raise BlueprinterError, "Context field `#{attr}` is immutable" }
        end
      end

      # Represents the final result of a `render` call that shouldn't be further modified by extensions
      # @!attribute [r] value
      #   @return [Object]
      Serialized = Struct.new(:value)
    end
  end
end
