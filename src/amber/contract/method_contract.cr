require "json"

module Amber::Contract
  # What a parameter's contract says about it.
  enum BoundaryKind
    # A numeric range (`Amber::Contract::Range`).
    Range
    # A size of a String or collection (`Amber::Contract::Size`).
    Size
    # No bound, stated on purpose (`Amber::Contract::Unbounded`).
    Unbounded
  end

  # One parameter's contract, as the generated documentation and schemas read
  # it. Built at compile time from the parameter's annotation.
  struct ParameterContract
    include JSON::Serializable

    # The parameter's name as callers write it (its external name).
    getter parameter_name : String
    # The parameter's type restriction as the compiler prints it
    # (`Int8`, `UInt8 | ::Nil`).
    getter type_name : String
    # Which annotation states this parameter's contract.
    getter boundary_kind : BoundaryKind
    # The smallest accepted value or size; nil for an unbounded parameter.
    getter minimum : Int64?
    # The largest accepted value or size; nil for an unbounded parameter.
    getter maximum : Int64?
    # What a size counts: `bytes`, `characters` or `elements`.
    getter unit : String?
    # What passing nil asks for, when the type includes Nil.
    getter nil_means : String?
    # Why an unbounded parameter has no bound.
    getter reason : String?

    def initialize(@parameter_name : String, @type_name : String, @boundary_kind : BoundaryKind,
                   @minimum : Int64? = nil, @maximum : Int64? = nil, @unit : String? = nil,
                   @nil_means : String? = nil, @reason : String? = nil)
    end

    # The bound in words: `in -1..9`, `1 to 64 characters`, `any value`.
    def bound_text : String
      minimum_value = @minimum
      maximum_value = @maximum
      return "any value (#{@reason})" unless minimum_value && maximum_value
      return "in #{minimum_value}..#{maximum_value}" if @boundary_kind.range?
      "#{minimum_value} to #{maximum_value} #{@unit}"
    end

    # Writes this parameter's JSON Schema (draft 2020-12, as OpenAPI 3.1 uses).
    def to_json_schema(json : JSON::Builder) : Nil
      json.object do
        type_names = nilable? ? [json_type_name, "null"] : [json_type_name]
        json.field "type" do
          if type_names.size == 1
            json.string type_names.first
          else
            json.array { type_names.each { |name| json.string name } }
          end
        end
        write_bounds(json)
        nil_meaning = @nil_means
        unbounded_reason = @reason
        if nil_meaning
          json.field "description", "nil: #{nil_meaning}"
        elsif unbounded_reason
          json.field "description", "No bound: #{unbounded_reason}"
        end
      end
    end

    # True when the type restriction admits nil.
    def nilable? : Bool
      @type_name.ends_with?('?') || @type_name.includes?("Nil")
    end

    private def json_type_name : String
      return "integer" if @boundary_kind.range?
      return "array" if @unit == "elements"
      "string"
    end

    private def write_bounds(json : JSON::Builder) : Nil
      minimum_value = @minimum
      maximum_value = @maximum
      return unless minimum_value && maximum_value
      if @boundary_kind.range?
        json.field "minimum", minimum_value
        json.field "maximum", maximum_value
      elsif @unit == "elements"
        json.field "minItems", minimum_value
        json.field "maxItems", maximum_value
      elsif @unit == "bytes"
        # JSON Schema counts characters, and a character is 1 to 4 bytes in
        # UTF-8, so a byte bound becomes the character bounds it implies
        # plus the exact byte bound in an extension keyword.
        json.field "minLength", (minimum_value + 3) // 4
        json.field "maxLength", maximum_value
        json.field "x-minBytes", minimum_value
        json.field "x-maxBytes", maximum_value
      else
        json.field "minLength", minimum_value
        json.field "maxLength", maximum_value
      end
    end
  end

  # One contracted method: who owns it, how callers write it, and the contract
  # of each parameter in declaration order.
  struct MethodContract
    include JSON::Serializable

    # The method as callers write it: `Type.new`, `Type#method` or `Type.method`.
    getter method_label : String
    # Each parameter's contract, in declaration order.
    getter list_of_parameters : Array(ParameterContract)

    def initialize(@method_label : String, @list_of_parameters : Array(ParameterContract))
    end
  end
end
