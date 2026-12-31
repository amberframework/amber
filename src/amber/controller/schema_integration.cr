# Integrates Schema API with Amber controllers
require "../schema"

module Amber::Controller
  # Extension module that patches Base controller to include Schema API
  module SchemaIntegration
    macro included
      # Include the Schema::ControllerIntegration module
      include Amber::Schema::ControllerIntegration
      
      @original_params : Amber::Validators::Params?

      protected def original_params : Amber::Validators::Params
        @original_params ||= Amber::Validators::Params.new(context.params)
      end
      
      # Create an alias for the original params
      {% unless @type.has_method?(:legacy_params) %}
        protected def legacy_params
          original_params
        end
      {% end %}
      
      # Override params to provide a migration path
      protected def params
        # If we have validated schema data, create a wrapper that provides
        # backward compatibility with the old params interface
        if request_data = @request_data
          SchemaParamsWrapper.new(request_data, context.params, names_answered_only_from_validated_data)
        else
          # Fall back to original params behavior
          original_params
        end
      end
      
      # Every declared field's name and source name for the bound request
      # schema. `params` answers these from the validated data only. A source
      # name that is also a parameter of the matched route is left out: when no
      # field has that name, `params` answers it with the route's value.
      private def names_answered_only_from_validated_data : Set(String)
        list_of_names = Set(String).new
        action = @schema_action
        return list_of_names unless action
        schema_entry = Amber::Schema::Registry.request_schema(self.class.name, action)
        return list_of_names unless schema_entry

        route_params = route_params_of_this_request
        schema_entry.schema_class.fields.each do |name, field|
          list_of_names << name
          source_name = field.options["source_name"]?
          next unless source_name
          source_name_text = source_name.as_s?
          list_of_names << source_name_text if source_name_text && !route_params.has_key?(source_name_text)
        end
        list_of_names
      end

      # Helper method to access raw params when needed
      protected def raw_params
        context.params
      end
    end
  end

  # Wrapper class that provides backward compatibility between Schema API
  # and the existing Amber::Validators::Params interface.
  #
  # A key that names a declared schema field (by the field's name or its
  # `source_name`) is answered from the validated data and from nowhere
  # else: when validation left the field out, the key is absent here too,
  # whatever the query string, a form or the request body carries under that
  # name. A `source_name` that is also a parameter of the matched route is
  # answered with the route's value. Every other key is answered from the
  # validated data first and from the raw request params second.
  #
  # Read typed values with the controller's `validated_as(T)`; this wrapper
  # answers strings only.
  class SchemaParamsWrapper
    getter raw_params : Amber::Router::Params
    getter names_answered_only_from_validated_data : Set(String)

    # The Schema's validated data, which the wrapper answers as strings.
    private getter validated_data : Hash(String, JSON::Any) # JSON::Any: Amber::Schema's validated data map

    # Amber builds the wrapper from a bound schema's validated data.
    # :nodoc:
    def initialize(
      @validated_data : Hash(String, JSON::Any), # JSON::Any: Amber::Schema's validated data map
      @raw_params : Amber::Router::Params,
      @names_answered_only_from_validated_data : Set(String) = Set(String).new,
    )
    end

    # The value for *key* as a string; an object or array comes back as its
    # JSON text. Raises `KeyError` when a declared field has no validated
    # value.
    def [](key : String | Symbol) : String
      key_str = key.to_s
      if validated_value = validated_data[key_str]?
        return validated_value_as_text(validated_value) || ""
      end
      if names_answered_only_from_validated_data.includes?(key_str)
        raise KeyError.new("Missing param name: #{key_str.inspect}")
      end
      raw_params[key_str]
    end

    def []?(key : String | Symbol) : String?
      key_str = key.to_s
      return self[key_str] if validated_data.has_key?(key_str)
      return nil if names_answered_only_from_validated_data.includes?(key_str)
      raw_params[key_str]?
    end

    # Whether *key* has a value here: in the validated data, or, for a key no
    # schema field declares, in the raw params.
    def has_key?(key : String | Symbol) : Bool
      key_str = key.to_s
      return true if validated_data.has_key?(key_str)
      return false if names_answered_only_from_validated_data.includes?(key_str)
      raw_params.has_key?(key_str)
    end

    # Every value for *key*. A declared field has one validated value or none.
    def fetch_all(key : String | Symbol) : Array(String)
      key_str = key.to_s
      if validated_data.has_key?(key_str) || names_answered_only_from_validated_data.includes?(key_str)
        value = self[key_str]?
        return value ? [value] : [] of String
      end
      raw_params.fetch_all(key_str).map(&.to_s)
    end

    # Parses the value for *key* into *type*, as `Amber::Router::Params#json`
    # does: a missing or empty value, text that is not JSON, or JSON that
    # does not fit *type* raises `Amber::Exceptions::BadRequest`.
    def json(key : String | Symbol, type : T.class) : T forall T
      Amber::Router::Params.parse_json_value(key, self[key]?, type)
    end

    # JSON::Any: one value of Amber::Schema's validated data map
    private def validated_value_as_text(value : JSON::Any) : String?
      raw = value.raw
      if raw.is_a?(String)
        raw
      elsif raw.is_a?(Nil)
        nil
      elsif raw.is_a?(Int64) || raw.is_a?(Float64) || raw.is_a?(Bool)
        raw.to_s
      else
        value.to_json
      end
    end

    # Provide access to validation methods for migration
    @[Deprecated("Use Amber::Schema controller contracts; legacy params validation remains available for V2 migration compatibility")]
    def validation(&) : Amber::Validators::Params
      # Create a temporary Amber::Validators::Params for validation
      validator = Amber::Validators::Params.new(raw_params)
      with Amber::Validators::ValidationBuilder.new(validator) yield
      validator
    end

    # Validated data over raw params, as strings. A raw param that names a
    # declared field is left out; the field appears only with its validated
    # value.
    def to_h : Hash(String, String?)
      result = {} of String => String?

      raw_params.to_h.each do |key, value|
        next if names_answered_only_from_validated_data.includes?(key)
        result[key] = value
      end

      validated_data.each do |key, value|
        result[key] = validated_value_as_text(value)
      end

      result
    end

    # Access to raw unvalidated params
    def to_unsafe_h : Hash(String, String)
      raw_params.to_h
    end

    # Forward missing methods to raw params for full compatibility
    forward_missing_to @raw_params
  end
end

# Patch the Base controller to include Schema integration
class Amber::Controller::Base
  include Amber::Controller::SchemaIntegration
end
