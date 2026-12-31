# Base schema definition class
# Provides the foundation for defining request/response schemas
require "json"
require "./declared_by_schema"

module Amber::Schema
  class Definition
    # Internal field definition
    struct FieldDef
      property name : String
      property type : String
      property required : Bool = false
      property default : JSON::Any?
      property source : ParamSource = ParamSource::Body
      property validators : Array(Validator::Base) = [] of Validator::Base
      property options : Hash(String, JSON::Any) = {} of String => JSON::Any

      # Whether the schema names this field's source (`source:` or a `from_...`
      # block). A field without one reads the body, or the matched route when
      # the route has a parameter of its name.
      getter? has_a_declared_source : Bool

      def initialize(@name : String, @type : String, @required : Bool = false, @default : JSON::Any? = nil, @source : ParamSource = ParamSource::Body, @has_a_declared_source : Bool = false)
      end

      # :nodoc:
      #
      # Returns this field with lists of its own.
      def copy : FieldDef
        copy = self
        copy.validators = validators.dup
        copy.options = options.dup
        copy
      end
    end

    # Conditional field group
    struct ConditionalGroup
      property condition_field : String
      property condition_value : JSON::Any
      property fields : Array(FieldDef) = [] of FieldDef
      property required_fields : Array(String) = [] of String

      def initialize(@condition_field : String, @condition_value : JSON::Any)
      end
    end

    # Parameter source configuration
    struct SourceBlock
      property source : ParamSource
      property fields : Array(FieldDef) = [] of FieldDef

      def initialize(@source : ParamSource)
      end
    end

    # :nodoc:
    #
    # What this class declares, for reading. `Definition` itself declares
    # nothing, and a subclass answers for its parent until it has its own.
    def self.declared_by_schema : DeclaredBySchema
      DeclaredBySchema.new
    end

    # Gives each subclass declarations of its own, filled from its parent's
    # where the subclass is defined and so before the first request. An
    # `inherited` hook of an application's base schema runs earlier; when it
    # declares a field, its first declaration fills them.
    #
    # They are a constant, because `super` has to find the parent's: a class
    # variable in the parent's method would be the subclass's.
    macro inherited
      # :nodoc:
      DECLARED_BY_THIS_SCHEMA = ::Amber::Schema::DeclaredBySchema.new

      # :nodoc:
      def self.declared_by_schema : ::Amber::Schema::DeclaredBySchema
        DECLARED_BY_THIS_SCHEMA.started? ? DECLARED_BY_THIS_SCHEMA : super
      end

      # :nodoc:
      #
      # What this class declares, for adding to it.
      def self.declared_by_this_schema : ::Amber::Schema::DeclaredBySchema
        DECLARED_BY_THIS_SCHEMA.start_from(declared_by_schema) unless DECLARED_BY_THIS_SCHEMA.started?
        DECLARED_BY_THIS_SCHEMA
      end

      declared_by_this_schema
    end

    # The metadata that validation, the controllers and `OpenAPI` read. It holds
    # the inherited declarations and those of the class itself.
    def self.fields : Hash(String, FieldDef)
      declared_by_schema.fields
    end

    def self.required_fields : Array(String)
      declared_by_schema.required_fields
    end

    def self.validators : Array(Validator::Base)
      declared_by_schema.validators
    end

    def self.conditional_groups : Array(ConditionalGroup)
      declared_by_schema.conditional_groups
    end

    def self.source_blocks : Array(SourceBlock)
      declared_by_schema.source_blocks
    end

    # Returns the name of the type that `validates_to` gives for valid input, or
    # `nil` when neither this schema nor its parent declares one.
    def self.success_type : String?
      declared_by_schema.success_type
    end

    # Returns the name of the type that `validates_to` gives for refused input, or
    # `nil` when neither this schema nor its parent declares one.
    def self.failure_type : String?
      declared_by_schema.failure_type
    end

    def self.content_types : Array(String)
      declared_by_schema.content_types
    end

    def self.additional_properties? : Bool
      declared_by_schema.additional_properties?
    end

    def self.nested_schemas : Hash(String, Definition.class)
      declared_by_schema.nested_schemas
    end

    def self.nested_array_schemas : Hash(String, Definition.class)
      declared_by_schema.nested_array_schemas
    end

    def self.requires_together_groups : Array(Array(String))
      declared_by_schema.requires_together_groups
    end

    def self.requires_one_of_groups : Array(Array(String))
      declared_by_schema.requires_one_of_groups
    end

    # Instance variables
    getter raw_data : Hash(String, JSON::Any)
    getter errors = [] of Error
    getter validated_data : Hash(String, JSON::Any)? = nil
    @validation_data = {} of String => JSON::Any
    # Storage for validated nested schema instances
    @nested_schemas = {} of String => Definition

    def initialize(@raw_data : Hash(String, JSON::Any))
    end

    # Main validation method - returns legacy Result for backward compatibility
    def validate : LegacyResult
      @errors.clear
      @nested_schemas.clear
      @validated_data = nil
      @validation_data = {} of String => JSON::Any

      validate_additional_properties
      validate_required_fields
      @validation_data = build_validation_data

      validate_fields
      run_validators
      validate_conditionals

      if @errors.empty?
        @validated_data = @validation_data
        LegacyResult.success(@validated_data.not_nil!)
      else
        @validated_data = nil
        LegacyResult.failure(@errors, @raw_data)
      end
    end

    # New validation method that returns typed Result
    def validate_typed : Success(Hash(String, JSON::Any)) | Failure(Hash(String, JSON::Any))
      result = self.validate

      if result.success? && result.data
        Success(Hash(String, JSON::Any)).new(result.data.not_nil!)
      else
        Failure(Hash(String, JSON::Any)).new(ValidationFailure.new(result.errors, @raw_data, result.warnings))
      end
    end

    # DSL Macros

    # :nodoc:
    macro to_json_any(value)
      {% if value.is_a?(ArrayLiteral) || value.is_a?(TupleLiteral) %}
        ::JSON::Any.new([
          {% for item in value %}
            to_json_any({{item}}),
          {% end %}
        ] of ::JSON::Any)
      {% elsif value.is_a?(HashLiteral) %}
        ::JSON::Any.new({
          {% for k, v in value %}
            ({{k}}).to_s => to_json_any({{v}}),
          {% end %}
        } of ::String => ::JSON::Any)
      {% elsif value.is_a?(NamedTupleLiteral) %}
        ::JSON::Any.new({
          {% for k, v in value %}
            {{k.stringify}} => to_json_any({{v}}),
          {% end %}
        } of ::String => ::JSON::Any)
      {% else %}
        ::JSON::Any.new({{value}})
      {% end %}
    end

    # :nodoc:
    macro decode_field_value(expr, target_type)
      {% type_str = target_type.stringify %}
      {% clean_type = type_str.starts_with?("::") ? type_str[2..-1] : type_str %}
      {% if clean_type == "JSON::Any" %}
        ({{expr}})
      {% elsif clean_type == "String" %}
        ({{expr}}).as_s
      {% elsif clean_type == "Int32" %}
        ({{expr}}).as_i
      {% elsif clean_type == "Int64" %}
        ({{expr}}).as_i64
      {% elsif clean_type == "Float32" %}
        ({{expr}}).as_f32
      {% elsif clean_type == "Float64" %}
        ({{expr}}).as_f
      {% elsif clean_type == "Bool" %}
        ({{expr}}).as_bool
      {% elsif clean_type == "Time" %}
        ::Time.parse_iso8601(({{expr}}).as_s)
      {% elsif clean_type == "UUID" %}
        ::UUID.new(({{expr}}).as_s)
      {% elsif target_type.is_a?(Generic) && (target_type.name.stringify == "Array" || target_type.name.stringify == "::Array") && target_type.type_vars.size == 1 %}
        {% elem_type = target_type.type_vars[0] %}
        {% if elem_type.stringify == "JSON::Any" || elem_type.stringify == "::JSON::Any" %}
          ({{expr}}).as_a
        {% else %}
          ({{expr}}).as_a.map { |%item| decode_field_value(%item, {{elem_type}}) }
        {% end %}
      {% elsif target_type.is_a?(Generic) && (target_type.name.stringify == "Hash" || target_type.name.stringify == "::Hash") && target_type.type_vars.size == 2 && (target_type.type_vars[0].stringify == "String" || target_type.type_vars[0].stringify == "::String") %}
        {% val_type = target_type.type_vars[1] %}
        {% if val_type.stringify == "JSON::Any" || val_type.stringify == "::JSON::Any" %}
          ({{expr}}).as_h
        {% else %}
          ({{expr}}).as_h.transform_values { |%val| decode_field_value(%val, {{val_type}}) }
        {% end %}
      {% else %}
        begin
          %raw = ({{expr}}).raw
          if %raw.is_a?({{target_type}})
            %raw
          else
            raise ::TypeCastError.new("Cannot cast #{%raw.class} to #{{{target_type.stringify}}}")
          end
        end
      {% end %}
    end

    # Define a field in the schema
    macro field(name, type, **options)
      {% field_name = name.id.stringify %}
      # The recorded name selects a registered coercion and is shown by a type
      # error. It is the type as the app wrote it. The shorthand macros root the
      # type they pass and record its short name: `string` records "String", as
      # `field name, String` does. `array` asks for `:unrooted`: the text of the
      # type as the compiler read it, without the first `::`.
      {% type_name = options[:__recorded_type] || type.stringify %}
      {% if type_name == :unrooted %}
        {% type_name = type.stringify[2..-1] %}
      {% end %}
      {% required = options[:required] || false %}
      {% default = options[:default] %}
      {% source = options[:source] || "::Amber::Schema::ParamSource::Body" %}
      {% if options[:pattern] || options[:filename_pattern] ||
              (options[:format] && !%w(email url uri uuid iso8601 datetime date time ipv4 ipv6 hostname).includes?(options[:format])) %}
        ::Amber::Schema::PatternEngine.use_regex
      {% end %}

      # Add to class storage
      declared_by_this_schema.replace_inherited_field({{field_name}})
      declared_by_this_schema.fields[{{field_name}}] = ::Amber::Schema::Definition::FieldDef.new(
        {{field_name}},
        {{type_name}},
        {{required}},
        {% if options.has_key?(:default) && !default.is_a?(NilLiteral) %}to_json_any({{default}}){% else %}nil{% end %},
        {{source.id}},
        has_a_declared_source: {{options[:source] ? true : false}}
      )

      {% if required %}
        declared_by_this_schema.required_fields << {{field_name}}
      {% end %}

      # Store options in field definition
      {% for key, value in options %}
        {% unless key == :required || key == :default || key == :source || key == :__recorded_type %}
          declared_by_this_schema.fields[{{field_name}}].options[{{key.stringify}}] = to_json_any({{value}})
        {% end %}
      {% end %}

      # Create getter for the field
      def {{name.id}} : {{type}}?
        if validated = @validated_data
          if value = validated[{{field_name}}]?
            return nil if value.raw.nil?
            return decode_field_value(value, {{type}})
          end
          return nil
        end

        if value = @raw_data[{{field_name}}]?
          if coerced = ::Amber::Schema::TypeCoercion.coerce(value, {{type_name}})
            decode_field_value(coerced, {{type}})
          end
        elsif default = self.class.fields[{{field_name}}].default
          if coerced = ::Amber::Schema::TypeCoercion.coerce(default, {{type_name}})
            decode_field_value(coerced, {{type}})
          end
        end
      rescue ::TypeCastError | ::KeyError | ::ArgumentError | ::Time::Format::Error | ::Time::Error | ::OverflowError
        nil
      end
    end

    # Define a nested schema field
    macro nested(name, schema_class, **options)
      {% field_name = name.id.stringify %}
      
      field {{name}}, ::Hash(::String, ::JSON::Any), __recorded_type: "Hash(String, JSON::Any)"{% for key, value in options %}, {{key.id}}: {{value}}{% end %}
      declared_by_this_schema.nested_schemas[{{field_name}}] = {{schema_class}}
      
      # Create typed getter for nested schema
      def {{name.id}}_schema : {{schema_class}}?
        @nested_schemas[{{field_name}}]?.try(&.as({{schema_class}}))
      end
      
      # Add nested schema validation
      declared_by_this_schema.validators << ::Amber::Schema::Validator::NestedField.new({{field_name}}) do |context|
        if data = context.data[{{field_name}}]?
          if hash_data = data.as_h?
            nested_schema = {{schema_class}}.new(hash_data)
            nested_result = nested_schema.validate
            
            if nested_result.success?
              # Store the validated nested schema for later access
              context.schema.@nested_schemas[{{field_name}}] = nested_schema
            else
              nested_result.errors.each do |error|
                # Prefix field name with parent field
                prefixed_error = ::Amber::Schema::Error.new(
                  {{field_name}} + "." + error.field,
                  error.message || "Validation failed",
                  error.code,
                  error.details
                )
                context.add_error(prefixed_error)
              end
            end
          end
        end
      end
    end

    # Helper macro for defining multiple fields that must be present together
    macro requires_together(*fields)
      declared_by_this_schema.requires_together_groups << {{fields.map { |field| field.id.stringify }}}.to_a
      declared_by_this_schema.validators << ::Amber::Schema::Validator::Custom.new do |context|
        field_names = {{fields.map { |field| field.id.stringify }}}.to_a
        present_fields = field_names.select do |field_name|
          (value = context.field_value(field_name)) && !value.raw.nil?
        end

        if present_fields.size > 0 && present_fields.size < field_names.size
          missing = field_names - present_fields
          context.add_error(::Amber::Schema::CustomValidationError.new(
            missing.first,
            "Fields #{field_names.join(", ")} must be present together",
            "requires_together"
          ))
        end
      end
    end

    # Helper macro for requiring exactly one of a set of fields
    macro requires_one_of(*fields)
      declared_by_this_schema.requires_one_of_groups << {{fields.map { |field| field.id.stringify }}}.to_a
      declared_by_this_schema.validators << ::Amber::Schema::Validator::Custom.new do |context|
        field_names = {{fields.map { |field| field.id.stringify }}}.to_a
        present_fields = field_names.select do |field_name|
          (value = context.field_value(field_name)) && !value.raw.nil?
        end

        if present_fields.size == 0
          context.add_error(::Amber::Schema::CustomValidationError.new(
            field_names.first,
            "One of #{field_names.join(", ")} must be present",
            "requires_one_of"
          ))
        elsif present_fields.size > 1
          context.add_error(::Amber::Schema::CustomValidationError.new(
            present_fields[1],
            "Only one of #{field_names.join(", ")} can be present",
            "requires_one_of"
          ))
        end
      end
    end

    # Define success and failure types
    macro validates_to(success_type, failure_type = ValidationError)
      declared_by_this_schema.success_type = {{success_type.stringify}}
      declared_by_this_schema.failure_type = {{failure_type.stringify}}
    end

    # Define supported content types
    macro content_type(*types)
      {% for type in types %}
        declared_by_this_schema.content_types << {{type}} unless declared_by_this_schema.content_types.includes?({{type}})
      {% end %}
    end

    # Keep additional input fields for compatibility by default. API contracts
    # can opt into a closed object with `additional_properties false`.
    macro additional_properties(allowed)
      declared_by_this_schema.additional_properties = {{allowed}}
    end

    # Define conditional field requirements. Conditional fields are regular
    # introspectable schema fields, but their `required` flag is moved out of
    # the global required set and into the matching conditional group.
    macro when_field(field, value, &block)
      {% condition_field = field.id.stringify %}
      {% expressions = block.body.is_a?(Expressions) ? block.body.expressions : [block.body] %}
      %current_conditional = ::Amber::Schema::Definition::ConditionalGroup.new({{condition_field}}, to_json_any({{value}}))
      {% for expression in expressions %}
        {% unless expression.is_a?(Call) && expression.name == "field" %}
          {% raise "when_field blocks only support field declarations" %}
        {% end %}
        {{expression}}
        {% conditional_name = expression.args[0].id.stringify %}
        {% required_argument = expression.named_args ? expression.named_args.find { |argument| argument.name == "required" } : nil %}
        {% required = required_argument ? required_argument.value : false %}
        declared_by_this_schema.required_fields.delete({{conditional_name}})
        %conditional_field = declared_by_this_schema.fields[{{conditional_name}}]
        %conditional_field.required = false
        declared_by_this_schema.fields[{{conditional_name}}] = %conditional_field
        %current_conditional.fields << %conditional_field
        {% if required %}
          %current_conditional.required_fields << {{conditional_name}}
        {% end %}
      {% end %}
      declared_by_this_schema.conditional_groups << %current_conditional
    end

    # Define conditional field requirements applied whenever *field* is present.
    macro when_present(field, &block)
      {% condition_field = field.id.stringify %}
      {% expressions = block.body.is_a?(Expressions) ? block.body.expressions : [block.body] %}
      %current_conditional = ::Amber::Schema::Definition::ConditionalGroup.new({{condition_field}}, ::JSON::Any.new("__present__"))
      {% for expression in expressions %}
        {% unless expression.is_a?(Call) && expression.name == "field" %}
          {% raise "when_present blocks only support field declarations" %}
        {% end %}
        {{expression}}
        {% conditional_name = expression.args[0].id.stringify %}
        {% required_argument = expression.named_args ? expression.named_args.find { |argument| argument.name == "required" } : nil %}
        {% required = required_argument ? required_argument.value : false %}
        declared_by_this_schema.required_fields.delete({{conditional_name}})
        %conditional_field = declared_by_this_schema.fields[{{conditional_name}}]
        %conditional_field.required = false
        declared_by_this_schema.fields[{{conditional_name}}] = %conditional_field
        %current_conditional.fields << %conditional_field
        {% if required %}
          %current_conditional.required_fields << {{conditional_name}}
        {% end %}
      {% end %}
      declared_by_this_schema.conditional_groups << %current_conditional
    end

    # :nodoc:
    macro define_source_block(param_source, block_name, &block)
      {% expressions = block.body.is_a?(Expressions) ? block.body.expressions : [block.body] %}
      %current_source = ::Amber::Schema::Definition::SourceBlock.new({{param_source}})
      {% for expression in expressions %}
        {% unless expression.is_a?(Call) && expression.name == "field" && expression.args.size == 2 %}
          {% raise "#{block_name.id} blocks only support field declarations" %}
        {% end %}
        field {{expression.args[0]}}, {{expression.args[1]}}, source: {{param_source}}{% if expression.named_args %}{% for argument in expression.named_args %}{% unless argument.name == "source" %}, {{argument.name}}: {{argument.value}}{% end %}{% end %}{% end %}
        %current_source.fields << declared_by_this_schema.fields[{{expression.args[0].id.stringify}}]
      {% end %}
      declared_by_this_schema.source_blocks << %current_source
    end

    # Declares fields sourced from URL query parameters.
    macro from_query(&block)
      define_source_block(::Amber::Schema::ParamSource::Query, from_query) do
        {{block.body}}
      end
    end

    # Declares fields sourced from route path parameters.
    macro from_path(&block)
      define_source_block(::Amber::Schema::ParamSource::Path, from_path) do
        {{block.body}}
      end
    end

    # Declares fields sourced from the request body.
    macro from_body(&block)
      define_source_block(::Amber::Schema::ParamSource::Body, from_body) do
        {{block.body}}
      end
    end

    # Declares fields sourced from HTTP request headers.
    macro from_header(&block)
      define_source_block(::Amber::Schema::ParamSource::Header, from_header) do
        {{block.body}}
      end
    end

    # Adds a custom validator: the method named *method_name*, or a block. The
    # block receives the `Validator::Context`, named by the block's argument or,
    # when the block takes none, available as `context`. The block takes zero or
    # one argument; a second argument, or a block beside a method name, is a
    # compile-time error.
    macro validate(method_name = nil, &block)
      {% if method_name && block %}
        {% raise "validate takes a method name or a block; this call has both #{method_name.id} and a block" %}
      {% elsif method_name %}
        # For method-based validators, create a wrapper that calls the method
        # The method is expected to add errors to @errors directly
        declared_by_this_schema.validators << ::Amber::Schema::Validator::Custom.new do |context|
          # The context.schema is the actual instance being validated
          # We need to call the method on it, but since it adds to @errors
          # and those get transferred later, it should work

          # Save the error count before calling the method
          error_count_before = context.schema.errors.size

          # Use a case statement to handle different schema types
          case context.schema
          when self
            context.schema.as(self).{{method_name.id}}
          else
            # This shouldn't happen but handle gracefully
          end

          # Check if new errors were added
          error_count_after = context.schema.errors.size

          # The errors are already in @errors, they'll be handled by run_validators
        end
      {% else %}
        {% if block.is_a?(Nop) %}
          {% raise "validate requires a method name or a block" %}
        {% end %}
        {% if block.args.size > 1 %}
          {% raise "validate passes one argument to its block, the validation context; this block takes #{block.args.size} (#{block.args.join(", ").id})" %}
        {% end %}
        {% block_argument = block.args.empty? ? nil : block.args.first %}
        declared_by_this_schema.validators << ::Amber::Schema::Validator::Custom.new do |{% if block_argument %}{{block_argument.id}}{% else %}context{% end %}|
          {{block.body}}
        end
      {% end %}
    end

    # Helper methods for validation

    private def validate_required_fields
      self.class.required_fields.each do |field_name|
        unless @raw_data.has_key?(field_name)
          @errors << ::Amber::Schema::RequiredFieldError.new(field_name)
        end
      end
    end

    private def validate_additional_properties
      return if self.class.additional_properties?

      @raw_data.each_key do |field_name|
        unless self.class.fields.has_key?(field_name)
          @errors << ::Amber::Schema::UnexpectedFieldError.new(field_name)
        end
      end
    end

    # Normalize source values once. Constraints, custom validators, result data,
    # and typed getters all consume this request-local representation.
    private def build_validation_data : Hash(String, JSON::Any)
      data = {} of String => JSON::Any
      if self.class.additional_properties?
        @raw_data.each do |field_name, value|
          data[field_name] = value unless self.class.fields.has_key?(field_name)
        end
      end
      self.class.fields.each do |field_name, field_def|
        if value = @raw_data[field_name]?
          if value.raw.nil?
            data[field_name] = value
            if field_def.required
              error_info = ::Amber::Schema::TypeCoercion.coercion_error(field_name, value, field_def.type)
              @errors << ::Amber::Schema::TypeMismatchError.new(field_name, field_def.type, error_info.source_type)
            end
          elsif coerced = ::Amber::Schema::TypeCoercion.coerce(value, field_def.type)
            data[field_name] = coerced
          else
            error_info = ::Amber::Schema::TypeCoercion.coercion_error(field_name, value, field_def.type)
            @errors << ::Amber::Schema::TypeMismatchError.new(field_name, field_def.type, error_info.source_type)
          end
        elsif default = field_def.default
          if coerced = ::Amber::Schema::TypeCoercion.coerce(default, field_def.type)
            data[field_name] = coerced
          else
            error_info = ::Amber::Schema::TypeCoercion.coercion_error(field_name, default, field_def.type)
            @errors << ::Amber::Schema::TypeMismatchError.new(field_name, field_def.type, error_info.source_type)
          end
        end
      end
      data
    end

    private def validate_fields
      self.class.fields.each do |field_name, field_def|
        if value = @validation_data[field_name]?
          validate_field_constraints(field_name, field_def, value)
        end
      end
    end

    private def validate_field_constraints(field_name : String, field_def : FieldDef, value : JSON::Any)
      # Skip constraint validation for nil values
      return if value.raw.nil?

      # Validate based on options like min, max, format, etc.
      options = field_def.options

      # For numeric constraints, compare exact Int64 values when both sides are
      # integers so 64-bit values above 2^53 do not lose precision in Float64.
      if options.has_key?("min") || options.has_key?("max")
        int_value : Int64? = nil
        numeric_value : Float64? = nil

        if field_def.type.includes?("Int")
          if coerced = ::Amber::Schema::TypeCoercion.coerce(value, "Int64")
            int_value = coerced.as_i64
            numeric_value = int_value.to_f64
          end
        elsif field_def.type.includes?("Float")
          if coerced = ::Amber::Schema::TypeCoercion.coerce(value, "Float64")
            numeric_value = coerced.as_f
          end
        elsif raw_int = value.as_i64?
          int_value = raw_int
          numeric_value = raw_int.to_f64
        elsif float_value = value.as_f?
          numeric_value = float_value
        end

        if min = options["min"]?
          if int_value && (min_int = min.as_i64?)
            if int_value < min_int
              @errors << ::Amber::Schema::RangeError.new(field_name, min: min_int.to_f64, value: int_value.to_f64)
            end
          elsif numeric_value && numeric_value < min.as_f
            @errors << ::Amber::Schema::RangeError.new(field_name, min: min.as_f, value: numeric_value)
          end
        end

        if max = options["max"]?
          if int_value && (max_int = max.as_i64?)
            if int_value > max_int
              @errors << ::Amber::Schema::RangeError.new(field_name, max: max_int.to_f64, value: int_value.to_f64)
            end
          elsif numeric_value && numeric_value > max.as_f
            @errors << ::Amber::Schema::RangeError.new(field_name, max: max.as_f, value: numeric_value)
          end
        end
      end

      # For string constraints, coerce to string first if needed
      if min_length = options["min_length"]?
        string_value = if value.as_s?
                         value.as_s
                       elsif coerced = ::Amber::Schema::TypeCoercion.coerce(value, "String")
                         coerced.as_s
                       end

        if string_value
          if string_value.size < min_length.as_i
            @errors << ::Amber::Schema::LengthError.new(field_name, min: min_length.as_i, actual: string_value.size)
          end
        end
      end

      if max_length = options["max_length"]?
        string_value = if value.as_s?
                         value.as_s
                       elsif coerced = ::Amber::Schema::TypeCoercion.coerce(value, "String")
                         coerced.as_s
                       end

        if string_value
          if string_value.size > max_length.as_i
            @errors << ::Amber::Schema::LengthError.new(field_name, max: max_length.as_i, actual: string_value.size)
          end
        end
      end

      # Enum validation
      if enum_values = options["enum"]?
        if enum_array = enum_values.as_a?
          coerced_value = ::Amber::Schema::TypeCoercion.coerce(value, field_def.type)
          coerced_enum = enum_array.compact_map { |candidate| ::Amber::Schema::TypeCoercion.coerce(candidate, field_def.type) }
          unless coerced_value && coerced_enum.includes?(coerced_value)
            @errors << ::Amber::Schema::CustomValidationError.new(
              field_name,
              "Value must be one of: #{enum_array.map(&.to_s).join(", ")}",
              "invalid_enum_value"
            )
          end
        end
      end

      # Format validation
      if format = options["format"]?
        validate_format(field_name, value, format.as_s)
      end

      # Pattern validation (regex)
      if pattern = options["pattern"]?
        if string_value = value.as_s?
          unless PatternEngine.matches?(pattern.as_s, string_value)
            @errors << ::Amber::Schema::InvalidFormatError.new(field_name, "pattern #{pattern}", string_value)
          end
        end
      end

      # File validation (for File type fields)
      if field_def.type == "Hash(String, JSON::Any)" &&
         (options.has_key?("min_size") || options.has_key?("max_size") ||
         options.has_key?("allowed_types") || options.has_key?("allowed_extensions") ||
         options.has_key?("filename_pattern"))
        file_errors = Parser::FileUploadValidator.validate_file(field_name, value, options)
        file_errors.each { |error| @errors << error }
      end
    end

    private def validate_format(field_name : String, value : JSON::Any, format : String)
      string_value = value.as_s? || ::Amber::Schema::TypeCoercion.coerce(value, "String").try(&.as_s?) || return

      case format
      when "email"
        unless ::Amber::Support::TextFormats.loose_email?(string_value)
          @errors << ::Amber::Schema::InvalidFormatError.new(field_name, "email", string_value)
        end
      when "url", "uri"
        begin
          uri = URI.parse(string_value)
          # A valid URL should have at least a scheme and host
          unless uri.scheme && uri.host && !uri.host.not_nil!.empty?
            @errors << ::Amber::Schema::InvalidFormatError.new(field_name, "URL", string_value)
          end
        rescue
          @errors << ::Amber::Schema::InvalidFormatError.new(field_name, "URL", string_value)
        end
      when "uuid"
        unless ::Amber::Schema::TypeCoercion.parse_uuid?(string_value)
          @errors << ::Amber::Schema::InvalidFormatError.new(field_name, "UUID", string_value)
        end
      when "iso8601", "datetime"
        begin
          unless ::Amber::Support::TextFormats.iso8601_datetime?(string_value)
            @errors << ::Amber::Schema::InvalidFormatError.new(field_name, "ISO8601 datetime", string_value)
            return
          end
          begin
            Time.parse_rfc3339(string_value)
          rescue Time::Format::Error
            Time.parse_iso8601(string_value)
          end
        rescue Time::Format::Error | Time::Error | ArgumentError
          @errors << ::Amber::Schema::InvalidFormatError.new(field_name, "ISO8601 datetime", string_value)
        end
      when "date"
        begin
          unless ::Amber::Support::TextFormats.iso_date?(string_value)
            @errors << ::Amber::Schema::InvalidFormatError.new(field_name, "date (YYYY-MM-DD)", string_value)
            return
          end
          Time.parse(string_value, "%F", Time::Location::UTC)
        rescue Time::Format::Error | ArgumentError
          @errors << ::Amber::Schema::InvalidFormatError.new(field_name, "date (YYYY-MM-DD)", string_value)
        end
      when "time"
        begin
          time_format = case string_value.bytesize
                        when 5 then "%H:%M"
                        when 8 then "%H:%M:%S"
                        else
                          @errors << ::Amber::Schema::InvalidFormatError.new(field_name, "time (HH:MM[:SS])", string_value)
                          return
                        end
          parsed = Time.parse(string_value, time_format, Time::Location::UTC)
          unless parsed.to_s(time_format) == string_value
            @errors << ::Amber::Schema::InvalidFormatError.new(field_name, "time (HH:MM[:SS])", string_value)
          end
        rescue Time::Format::Error | ArgumentError
          @errors << ::Amber::Schema::InvalidFormatError.new(field_name, "time (HH:MM[:SS])", string_value)
        end
      when "ipv4"
        unless ::Amber::Support::TextFormats.ipv4?(string_value)
          @errors << ::Amber::Schema::InvalidFormatError.new(field_name, "IPv4 address", string_value)
        end
      when "ipv6"
        unless ::Amber::Support::TextFormats.ipv6?(string_value)
          @errors << ::Amber::Schema::InvalidFormatError.new(field_name, "IPv6 address", string_value)
        end
      when "hostname"
        unless ::Amber::Support::TextFormats.hostname?(string_value)
          @errors << ::Amber::Schema::InvalidFormatError.new(field_name, "hostname", string_value)
        end
      else
        # Custom format - treat as regex pattern
        begin
          unless PatternEngine.matches?(format, string_value)
            @errors << ::Amber::Schema::InvalidFormatError.new(field_name, format, string_value)
          end
        rescue missing_engine : PatternEngine::MissingEngineError
          raise missing_engine
        rescue
          # Invalid regex format
          @errors << ::Amber::Schema::CustomValidationError.new(field_name, "Invalid format specification: #{format}", "invalid_format")
        end
      end
    end

    private def run_validators
      temp_result = LegacyResult.success(@validation_data)
      context = Validator::Context.new(@validation_data, temp_result, self)

      self.class.validators.each do |validator|
        validator.validate(context)
      end

      # Add any errors from context to our errors
      context.result.errors.each do |error|
        @errors << error
      end
    end

    private def validate_conditionals
      self.class.conditional_groups.each do |group|
        # Check if condition is met
        if should_apply_conditional?(group)
          # Validate required fields in this group
          group.required_fields.each do |field_name|
            if !@raw_data.has_key?(field_name)
              @errors << ::Amber::Schema::RequiredFieldError.new(field_name)
            elsif (value = @raw_data[field_name]?) && value.raw.nil?
              if field_def = self.class.fields[field_name]?
                error_info = ::Amber::Schema::TypeCoercion.coercion_error(field_name, value, field_def.type)
                @errors << ::Amber::Schema::TypeMismatchError.new(field_name, field_def.type, error_info.source_type)
              end
            end
          end

          # Conditional fields were normalized and constrained by the common
          # field pass. This block owns only conditional requiredness.
        end
      end
    end

    private def should_apply_conditional?(group : ConditionalGroup) : Bool
      if group.condition_value.as_s? == "__present__"
        # Special case for when_present
        @raw_data.has_key?(group.condition_field)
      else
        # Check if field value matches condition
        if value = @validation_data[group.condition_field]?
          value == group.condition_value
        else
          false
        end
      end
    end

    # Class methods for introspection
    def self.has_field?(name : String) : Bool
      declared_by_schema.fields.has_key?(name)
    end

    def self.field_names : Array(String)
      declared_by_schema.fields.keys
    end

    def self.required_field_names : Array(String)
      declared_by_schema.required_fields
    end

    # Returns whether any field or source block reads from route path parameters.
    def self.uses_path_params? : Bool
      source_blocks.any? { |block| block.source == ParamSource::Path } ||
        fields.any? { |_, field_def| field_def.source == ParamSource::Path }
    end

    # Returns whether any field or source block reads from URL query parameters.
    def self.uses_query_params? : Bool
      source_blocks.any? { |block| block.source == ParamSource::Query } ||
        fields.any? { |_, field_def| field_def.source == ParamSource::Query }
    end

    # Returns whether any field or source block reads from the request body.
    def self.uses_body_params? : Bool
      source_blocks.any? { |block| block.source == ParamSource::Body } ||
        fields.any? { |_, field_def| field_def.source == ParamSource::Body }
    end

    # Returns whether any field or source block reads from HTTP request headers.
    def self.uses_header_params? : Bool
      source_blocks.any? { |block| block.source == ParamSource::Header } ||
        fields.any? { |_, field_def| field_def.source == ParamSource::Header }
    end

    # Parse incoming data and return a result
    def parse : LegacyResult
      validate
    end

    # Convert validated data to hash
    def to_h : Hash(String, JSON::Any)
      @validated_data || @raw_data
    end

    # Check if schema has conditionals
    def self.has_conditionals? : Bool
      !declared_by_schema.conditional_groups.empty?
    end

    # Get all conditionals for introspection
    def self.conditionals : Array(ConditionalGroup)
      declared_by_schema.conditional_groups
    end
  end

  # Parameter source enumeration
  enum ParamSource
    Path
    Query
    Body
    Header
    Cookie
    Form
    Multipart
  end
end
