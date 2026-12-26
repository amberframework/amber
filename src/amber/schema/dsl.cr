# Shorthand macros that delegate to Definition's authoritative field contract.
module Amber::Schema
  module DSL
    macro string(name, required = false, **options)
      field {{name}}, ::String, __recorded_type: "String", required: {{required}}{% for key, value in options %}, {{key.id}}: {{value}}{% end %}
    end

    macro integer(name, required = false, **options)
      field {{name}}, ::Int32, __recorded_type: "Int32", required: {{required}}{% for key, value in options %}, {{key.id}}: {{value}}{% end %}
    end

    macro float(name, required = false, **options)
      field {{name}}, ::Float64, __recorded_type: "Float64", required: {{required}}{% for key, value in options %}, {{key.id}}: {{value}}{% end %}
    end

    macro boolean(name, required = false, **options)
      field {{name}}, ::Bool, __recorded_type: "Bool", required: {{required}}{% for key, value in options %}, {{key.id}}: {{value}}{% end %}
    end

    # Declares an array field, defaulting to `Array(::JSON::Any)` elements.
    macro array(name, of type = ::JSON::Any, required = false, **options)
      field {{name}}, ::Array({{type}}), __recorded_type: {{"Array(#{type})"}}, required: {{required}}{% for key, value in options %}, {{key.id}}: {{value}}{% end %}
    end

    macro hash(name, required = false, **options)
      field {{name}}, ::Hash(::String, ::JSON::Any), __recorded_type: "Hash(String, JSON::Any)", required: {{required}}{% for key, value in options %}, {{key.id}}: {{value}}{% end %}
    end

    macro datetime(name, required = false, **options)
      field {{name}}, ::Time, __recorded_type: "Time", required: {{required}}{% for key, value in options %}, {{key.id}}: {{value}}{% end %}
    end

    macro validates_length(field, min = nil, max = nil)
      {% unless min.is_a?(NilLiteral) %}
        declared_by_this_schema.fields[{{field.id.stringify}}].options["min_length"] = ::JSON::Any.new({{min}})
      {% end %}
      {% unless max.is_a?(NilLiteral) %}
        declared_by_this_schema.fields[{{field.id.stringify}}].options["max_length"] = ::JSON::Any.new({{max}})
      {% end %}
    end

    macro validates_range(field, min = nil, max = nil)
      {% unless min.is_a?(NilLiteral) %}
        declared_by_this_schema.fields[{{field.id.stringify}}].options["min"] = ::JSON::Any.new({{min}})
      {% end %}
      {% unless max.is_a?(NilLiteral) %}
        declared_by_this_schema.fields[{{field.id.stringify}}].options["max"] = ::JSON::Any.new({{max}})
      {% end %}
    end

    macro validates_format(field, format)
      {% format_value = format.is_a?(SymbolLiteral) ? format.id.stringify : format %}
      {% unless %w(email url uri uuid iso8601 datetime date time ipv4 ipv6 hostname).includes?(format_value) %}
        ::Amber::Schema::PatternEngine.use_regex
      {% end %}
      declared_by_this_schema.fields[{{field.id.stringify}}].options["format"] = ::JSON::Any.new({{format_value}})
    end

    macro validates_pattern(field, pattern, message = nil)
      ::Amber::Schema::PatternEngine.use_regex
      declared_by_this_schema.fields[{{field.id.stringify}}].options["pattern"] = ::JSON::Any.new({{pattern}})
    end

    macro validates_enum(field, values)
      declared_by_this_schema.fields[{{field.id.stringify}}].options["enum"] = ::JSON::Any.new([
        {% for value in values %}
          ::JSON::Any.new({{value}}),
        {% end %}
      ] of ::JSON::Any)
    end

    # Adds a custom validator. With *field*, the block receives the field's
    # value (when present) and a `false` result adds a `CustomValidationError`;
    # without it, the block receives the `Validator::Context`, named by the
    # block's argument or, when the block takes none, available as `context`.
    # The block takes zero or one argument; a missing block or a second
    # argument is a compile-time error.
    macro validates(field = nil, &block)
      {% if field %}
        {% call_text = "validates #{field}" %}
        {% argument_text = "the field's value" %}
        {% example = "validates #{field} do |value| ... end" %}
      {% else %}
        {% call_text = "validates" %}
        {% argument_text = "the validation context" %}
        {% example = "validates do |context| ... end" %}
      {% end %}
      {% unless block %}
        {% raise "#{call_text.id} needs a block, such as #{example.id}" %}
      {% end %}
      {% if block.args.size > 1 %}
        {% raise "#{call_text.id} passes one argument to its block, #{argument_text.id}; this block takes #{block.args.size} (#{block.args.join(", ").id})" %}
      {% end %}
      {% block_argument = block.args.empty? ? nil : block.args.first %}
      {% if field %}
        declared_by_this_schema.validators << ::Amber::Schema::Validator::Custom.new do |%context|
          if %value = %context.field_value({{field.id.stringify}})
            {% if block_argument %}
              {{block_argument.id}} = %value
            {% end %}
            %valid = begin
              {{block.body}}
            end
            if %valid == false
              %context.add_error(::Amber::Schema::CustomValidationError.new(
                {{field.id.stringify}},
                "Field '#{{{field.id.stringify}}}' failed custom validation"
              ))
            end
          end
        end
      {% else %}
        declared_by_this_schema.validators << ::Amber::Schema::Validator::Custom.new do |{% if block_argument %}{{block_argument.id}}{% else %}context{% end %}|
          {{block.body}}
        end
      {% end %}
    end

    macro embedded(name, schema_class, required = false, **options)
      nested {{name}}, {{schema_class}}, required: {{required}}{% for key, value in options %}, {{key.id}}: {{value}}{% end %}
    end

    macro embedded_array(name, schema_class, required = false, **options)
      {% field_name = name.id.stringify %}
      field {{name}}, ::Array(::Hash(::String, ::JSON::Any)), __recorded_type: "Array(Hash(String, JSON::Any))", required: {{required}}{% for key, value in options %}, {{key.id}}: {{value}}{% end %}
      declared_by_this_schema.nested_array_schemas[{{field_name}}] = {{schema_class}}

      declared_by_this_schema.validators << ::Amber::Schema::Validator::NestedField.new({{field_name}}) do |context|
        if array_data = context.field_value({{field_name}})
          if array = array_data.as_a?
            array.each_with_index do |item, index|
              if hash = item.as_h?
                result = {{schema_class}}.new(hash).validate
                result.errors.each do |error|
                  context.add_error(::Amber::Schema::Error.new(
                    {{field_name}} + "[#{index}].#{error.field}",
                    error.message || "Validation failed",
                    error.code,
                    error.details
                  ))
                end
              end
            end
          end
        end
      end
    end

    # Adds a validator that runs only when *condition* is true. The condition
    # reads the `Validator::Context` as `context`. The block receives it too,
    # named by the block's argument or, when the block takes none, available as
    # `context`. The block takes zero or one argument; a missing block or a
    # second argument is a compile-time error.
    macro validates_if(condition, &block)
      {% unless block %}
        {% raise "validates_if needs a block, such as validates_if condition do |context| ... end" %}
      {% end %}
      {% if block.args.size > 1 %}
        {% raise "validates_if passes one argument to its block, the validation context; this block takes #{block.args.size} (#{block.args.join(", ").id})" %}
      {% end %}
      {% block_argument = block.args.empty? ? nil : block.args.first %}
      declared_by_this_schema.validators << ::Amber::Schema::Validator::Conditional.new(
        ->(context : ::Amber::Schema::Validator::Context) { {{condition}} },
        ::Amber::Schema::Validator::Custom.new do |{% if block_argument %}{{block_argument.id}}{% else %}context{% end %}|
          {{block.body}}
        end
      )
    end

    macro validation_group(name, &block)
      {{block.body}}
    end
  end
end
