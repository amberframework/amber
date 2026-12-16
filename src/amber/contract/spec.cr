require "spec"
require "../contract"

module Amber::Contract
  # Writes the boundary specs for every contracted method of *type*, from its
  # contracts, so the boundary is stated once and the specs cannot drift
  # from it.
  #
  # For each bounded parameter the specs check that:
  # - its integer type is the smallest one that holds the range (unsigned
  #   when the range has no negative values);
  # - the smallest and the largest valid value are accepted;
  # - one step below the smallest and one step above the largest are refused
  #   with `Amber::Contract::BoundaryError` and its exact message, or, when
  #   the type cannot hold that value, that the type's own limit is the bound;
  # - nil is accepted when the type admits it, and the contract says what nil
  #   means.
  #
  # While one parameter is tested, every other parameter takes its example:
  # the smallest value of a range, the smallest size of a size, or the
  # `example` of an `Unbounded` contract. A contracted method whose
  # parameter states no contract does not compile here.
  #
  # Methods other than `initialize` need a receiver: give it as the block.
  #
  # ```
  # require "amber/contract/spec"
  #
  # Amber::Contract.describe_boundaries(Amber::Pipe::Compression)
  # Amber::Contract.describe_boundaries(TextHost) { TextHost.new }
  # ```
  macro describe_boundaries(type, &receiver)
    {% resolved = type.resolve %}
    {% integer_limits = {
         "Int8" => [-128, 127], "UInt8" => [0, 255],
         "Int16" => [-32768, 32767], "UInt16" => [0, 65535],
         "Int32" => [-2147483648, 2147483647], "UInt32" => [0, 4294967295],
       } %}
    {% found_a_contract = false %}

    describe {{ type }} do
      {% for group in [{resolved.methods, false}, {resolved.class.methods, true}] %}
      {% is_class_method = group[1] %}
      {% for method in group[0] %}
        # The `self.new` the compiler writes for each `initialize` carries its
        # annotations; `initialize` is the one that is wrapped.
        {% bounded = method.args.select { |arg| arg.annotation(::Amber::Contract::Range) || arg.annotation(::Amber::Contract::Size) } %}
        {% if is_class_method && method.name == "new" && resolved.methods.any? { |other| other.name == "initialize" && other.line_number == method.line_number && other.filename == method.filename } %}
          {% bounded = [] of Nil %}
        {% end %}
        {% unless bounded.empty? %}
          {% found_a_contract = true %}
          {% constructor = method.name == "initialize" %}
          {% label = constructor ? "#{resolved}.new" : (is_class_method ? "#{resolved}.#{method.name}" : "#{resolved}##{method.name}") %}
          {% if !constructor && !is_class_method && !receiver %}
            {% raise "Amber::Contract.describe_boundaries(#{type}): #{label} is an instance method; give its receiver as the block" %}
          {% end %}

          {% examples = {} of String => ASTNode %}
          {% for arg in method.args %}
            {% range = arg.annotation(::Amber::Contract::Range) %}
            {% size = arg.annotation(::Amber::Contract::Size) %}
            {% unbounded = arg.annotation(::Amber::Contract::Unbounded) %}
            {% base_type = arg.restriction.stringify.gsub(/ \| ::Nil|::Nil \| | \| Nil|Nil \| |\?/, "").gsub(/^::/, "") %}
            {% if range %}
              {% examples[arg.name.stringify] = "#{base_type.id}.new(#{range[:min]})".id %}
            {% elsif size %}
              {% examples[arg.name.stringify] = size[:unit] == "elements" ? "#{base_type.id}.new(#{size[:min]}) { #{size[:example_element]} }".id : "(\"a\" * #{size[:min]})".id %}
            {% elsif unbounded %}
              {% examples[arg.name.stringify] = unbounded[:example] %}
            {% else %}
              {% raise "Amber::Contract: #{label} *#{arg.name}* states no contract; add Range, Size or Unbounded so every parameter's boundary is stated" %}
            {% end %}
          {% end %}

          describe {{ label }} do
            {% if method.args.any? { |arg| arg.default_value } %}
              {% default_arguments = method.args.reject(&.default_value).map { |other| "#{other.name}: #{examples[other.name.stringify]}" }.join(", ").id %}
              {% default_call = constructor ? "#{type}.new(#{default_arguments})".id : (is_class_method ? "#{type}.#{method.name}(#{default_arguments})".id : "(#{receiver.body}).#{method.name}(#{default_arguments})".id) %}
              it "accepts its default values, which lie inside their bounds" do
                returned = {{ default_call }}
                {% if constructor %}
                  returned.should be_a({{ type }})
                {% elsif method.return_type %}
                  returned.should be_a({{ method.return_type }})
                {% end %}
              end
            {% end %}

            {% for arg in bounded %}
              {% range = arg.annotation(::Amber::Contract::Range) %}
              {% size = arg.annotation(::Amber::Contract::Size) %}
              {% restriction = arg.restriction.stringify %}
              {% base_type = restriction.gsub(/ \| ::Nil|::Nil \| | \| Nil|Nil \| |\?/, "").gsub(/^::/, "") %}
              {% nilable = restriction.ends_with?("?") || restriction.includes?("Nil") %}
              {% name = arg.name.stringify %}

              {% cases = [] of ASTNode %}
              {% if range %}
                {% minimum = range[:min] %}
                {% maximum = range[:max] %}
                {% bound_text = "in #{minimum}..#{maximum}" %}
                {% limits = integer_limits[base_type] %}

                {% smallest_type = nil %}
                {% candidates = minimum >= 0 ? ["UInt8", "UInt16", "UInt32"] : ["Int8", "Int16", "Int32"] %}
                {% for candidate in candidates %}
                  {% if smallest_type == nil && integer_limits[candidate][0] <= minimum && maximum <= integer_limits[candidate][1] %}
                    {% smallest_type = candidate %}
                  {% end %}
                {% end %}
                {% smallest_type = (minimum >= 0 ? "UInt64" : "Int64") if smallest_type == nil %}

                it "holds {{ minimum }}..{{ maximum }} in {{ base_type.id }}, the smallest integer type that fits" do
                  {% if base_type == smallest_type %}
                    ({{ base_type.id }}::MIN <= {{ minimum }}).should be_true
                    ({{ maximum }} <= {{ base_type.id }}::MAX).should be_true
                  {% else %}
                    fail "{{ name.id }} is {{ base_type.id }}, but {{ minimum }}..{{ maximum }} fits {{ smallest_type.id }}: declare {{ smallest_type.id }}"
                  {% end %}
                end

                {% cases << {"the smallest #{name.id}, #{minimum}", "#{base_type.id}.new(#{minimum})", true, ""} %}
                {% cases << {"the largest #{name.id}, #{maximum}", "#{base_type.id}.new(#{maximum})", true, ""} %}
                {% if limits && minimum - 1 < limits[0] %}
                  it "leaves nothing below {{ minimum }} to refuse: {{ base_type.id }} cannot hold it" do
                    {{ base_type.id }}::MIN.should eq({{ minimum }})
                  end
                {% else %}
                  {% cases << {"one step below the smallest #{name.id}, #{minimum - 1}", "#{base_type.id}.new(#{minimum - 1})", false, "#{minimum - 1}"} %}
                {% end %}
                {% if limits && maximum + 1 > limits[1] %}
                  it "leaves nothing above {{ maximum }} to refuse: {{ base_type.id }} cannot hold it" do
                    {{ base_type.id }}::MAX.should eq({{ maximum }})
                  end
                {% else %}
                  {% cases << {"one step above the largest #{name.id}, #{maximum + 1}", "#{base_type.id}.new(#{maximum + 1})", false, "#{maximum + 1}"} %}
                {% end %}
                {% nil_means = range[:nil_means] %}
              {% else %}
                {% minimum = size[:min] %}
                {% maximum = size[:max] %}
                {% unit = size[:unit] %}
                {% bound_text = "#{minimum} to #{maximum} #{unit.id}" %}
                {% elements = unit == "elements" %}
                {% smallest_value = elements ? "#{base_type.id}.new(#{minimum}) { #{size[:example_element]} }" : "(\"a\" * #{minimum})" %}
                {% largest_value = elements ? "#{base_type.id}.new(#{maximum}) { #{size[:example_element]} }" : "(\"a\" * #{maximum})" %}
                {% below_value = elements ? "#{base_type.id}.new(#{minimum - 1}) { #{size[:example_element]} }" : "(\"a\" * #{minimum - 1})" %}
                {% above_value = elements ? "#{base_type.id}.new(#{maximum + 1}) { #{size[:example_element]} }" : "(\"a\" * #{maximum + 1})" %}
                {% cases << {"the smallest #{name.id}, #{minimum} #{unit.id}", smallest_value, true, ""} %}
                {% cases << {"the largest #{name.id}, #{maximum} #{unit.id}", largest_value, true, ""} %}
                {% if minimum > 0 %}
                  {% cases << {"one step below the smallest #{name.id}, #{minimum - 1} #{unit.id}", below_value, false, "#{minimum - 1} #{unit.id}"} %}
                {% end %}
                {% cases << {"one step above the largest #{name.id}, #{maximum + 1} #{unit.id}", above_value, false, "#{maximum + 1} #{unit.id}"} %}
                {% nil_means = size[:nil_means] %}
              {% end %}

              {% if nilable %}
                {% cases << {"nil, which means: #{nil_means.id}", "nil", true, ""} %}
              {% end %}

              {% for boundary_case in cases %}
                {% call_arguments = method.args.map do |other|
                     value = other.name == arg.name ? boundary_case[1].id : examples[other.name.stringify]
                     "#{other.name}: #{value}"
                   end.join(", ").id %}
                {% call = constructor ? "#{type}.new(#{call_arguments})".id : (is_class_method ? "#{type}.#{method.name}(#{call_arguments})".id : "(#{receiver.body}).#{method.name}(#{call_arguments})".id) %}

                context "{{ (boundary_case[2] ? "at the boundary" : "just past the boundary").id }}: {{ boundary_case[0].id }}" do
                  {% if boundary_case[2] %}
                    it "accepts it" do
                      returned = {{ call }}
                      {% if constructor %}
                        returned.should be_a({{ type }})
                      {% elsif method.return_type %}
                        returned.should be_a({{ method.return_type }})
                      {% end %}
                    end
                  {% else %}
                    it "refuses it with Amber::Contract::BoundaryError and its exact message" do
                      error = expect_raises(::Amber::Contract::BoundaryError) do
                        {{ call }}
                      end
                      error.message.should eq("{{ label.id }}: {{ name.id }} must be {{ bound_text.id }}, got {{ boundary_case[3].id }}")
                    end
                  {% end %}
                end
              {% end %}
            {% end %}
          end
        {% end %}
      {% end %}
      {% end %}
    end

    {% unless found_a_contract %}
      {% raise "Amber::Contract.describe_boundaries(#{type}): no method of #{type} has a Range or Size contract" %}
    {% end %}
  end

  # Writes the boundary specs for an endpoint's request schema, from the
  # bounds its fields declare (`min`/`max` on an integer field,
  # `min_length`/`max_length` on a String field): the same declaration that
  # validates the request and writes its OpenAPI schema.
  #
  # *valid_payload* is a request that passes the schema, as a
  # `JSON::Serializable` value whose JSON names the schema's fields; each
  # case changes one field of it. A refused case must fail with the field's
  # own `out_of_range` or `invalid_length` error and no other error.
  #
  # Float fields and fractional bounds have no "one step outside", so they
  # get no generated cases here; state them as integers where you can, or
  # write their boundary specs by hand.
  #
  # ```
  # struct ListPostsRequest
  #   include JSON::Serializable
  #   getter per_page : Int32
  #
  #   def initialize(@per_page : Int32)
  #   end
  # end
  #
  # Amber::Contract.describe_schema_boundaries(ListPostsSchema, ListPostsRequest.new(per_page: 20))
  # ```
  def self.describe_schema_boundaries(schema_class : Amber::Schema::Definition.class, valid_payload : JSON::Serializable) : Nil
    valid_fields = schema_fields_of(valid_payload)
    describe schema_class do
      it "accepts the valid payload the boundary cases start from" do
        schema_class.new(valid_fields.dup).validate.success?.should be_true
      end

      found_a_bound = false
      schema_class.fields.each do |field_name, field|
        list_of_cases = schema_boundary_cases(field_name, field)
        found_a_bound = true unless list_of_cases.empty?
        list_of_cases.each do |boundary_case|
          context "#{boundary_case.accepted? ? "at the boundary" : "just past the boundary"}: #{boundary_case.description}" do
            payload = valid_fields.dup
            payload[field_name] = JSON::Any.new(boundary_case.value) # JSON::Any: one field of the Schema's input map
            if boundary_case.accepted?
              it "accepts it" do
                schema_class.new(payload).validate.success?.should be_true
              end
            else
              it "refuses it with #{boundary_case.error_code} on #{field_name} alone" do
                result = schema_class.new(payload).validate
                result.success?.should be_false
                result.errors.map { |error| {error.field, error.code} }.should eq([{field_name, boundary_case.error_code}])
                result.errors.first.message.should eq(boundary_case.error_message)
              end
            end
          end
        end
      end

      it "declares at least one bounded field" do
        found_a_bound.should be_true
      end
    end
  end

  # The field map a schema validates, built from *valid_payload*'s JSON.
  # Raises `ArgumentError` when that JSON is not an object.
  # :nodoc:
  def self.schema_fields_of(valid_payload : JSON::Serializable) : Hash(String, JSON::Any) # JSON::Any: the map Amber::Schema::Definition.new takes
    payload_json = valid_payload.to_json
    fields = JSON.parse(payload_json).as_h? # JSON::Any: read only to hand the Schema its own input map
    return fields if fields
    raise ArgumentError.new("describe_schema_boundaries needs a payload whose JSON is an object, got #{payload_json}")
  end

  # :nodoc:
  record SchemaBoundaryCase, description : String, value : Int64 | String, accepted : Bool,
    error_code : String = "", error_message : String = "" do
    def accepted? : Bool
      @accepted
    end
  end

  # :nodoc:
  def self.schema_boundary_cases(field_name : String, field : Amber::Schema::Definition::FieldDef) : Array(SchemaBoundaryCase)
    list_of_cases = [] of SchemaBoundaryCase
    options = field.options
    minimum = integer_option(options, "min")
    maximum = integer_option(options, "max")
    if field.type.includes?("Int")
      if minimum
        list_of_cases << SchemaBoundaryCase.new("the smallest #{field_name}, #{minimum}", minimum, true)
        list_of_cases << SchemaBoundaryCase.new("one step below the smallest #{field_name}, #{minimum - 1}", minimum - 1, false,
          "out_of_range", "Field '#{field_name}' must be at least #{minimum.to_f64}")
      end
      if maximum
        list_of_cases << SchemaBoundaryCase.new("the largest #{field_name}, #{maximum}", maximum, true)
        list_of_cases << SchemaBoundaryCase.new("one step above the largest #{field_name}, #{maximum + 1}", maximum + 1, false,
          "out_of_range", "Field '#{field_name}' must be at most #{maximum.to_f64}")
      end
    end

    minimum_length = integer_option(options, "min_length")
    maximum_length = integer_option(options, "max_length")
    if minimum_length
      list_of_cases << SchemaBoundaryCase.new("the shortest #{field_name}, #{minimum_length} characters", "a" * minimum_length, true)
      if minimum_length > 0
        list_of_cases << SchemaBoundaryCase.new("one character shorter than the shortest #{field_name}, #{minimum_length - 1}", "a" * (minimum_length - 1), false,
          "invalid_length", "Field '#{field_name}' must be at least #{minimum_length} characters")
      end
    end
    if maximum_length
      list_of_cases << SchemaBoundaryCase.new("the longest #{field_name}, #{maximum_length} characters", "a" * maximum_length, true)
      list_of_cases << SchemaBoundaryCase.new("one character longer than the longest #{field_name}, #{maximum_length + 1}", "a" * (maximum_length + 1), false,
        "invalid_length", "Field '#{field_name}' must be at most #{maximum_length} characters")
    end
    list_of_cases
  end

  private def self.integer_option(options : Hash(String, JSON::Any), key : String) : Int64? # JSON::Any: an Amber::Schema field's options map
    option = options[key]?
    return nil unless option
    option.as_i64?
  end
end
