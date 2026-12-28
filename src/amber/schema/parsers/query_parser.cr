# Query string parser for URL parameters
module Amber::Schema::Parser
  class QueryParser < Base
    def parse(value : JSON::Any) : JSON::Any
      # QueryParser operates on the full params hash, not individual values
      value
    end

    def can_parse?(value : JSON::Any) : Bool
      value.as_h?
    end

    # Parse query string into nested hash structure. Each pair is checked
    # against *limits* as it is decoded.
    def self.parse_query_string(query_string : String, limits : Amber::Configuration::ParamsConfig = Amber.settings.params) : Hash(String, JSON::Any)
      budget = Amber::Router::Parsers::ParamBudget.new(limits)
      result = {} of String => JSON::Any
      budget.each_form_pair(IO::Memory.new(query_string)) do |key, value|
        budget.check_key_shape!(key)
        set_nested_value_internal(result, key, budget) { parse_value(value) }
      end
      result
    end

    # Convert flat params to nested structure.
    #
    # Raises `Amber::Exceptions::ParameterLimitExceeded` when the params
    # exceed *limits*; see `Amber::Configuration::ParamsConfig`.
    def self.parse_params_to_nested(params : HTTP::Params | Hash(String, String), limits : Amber::Configuration::ParamsConfig = Amber.settings.params) : Hash(String, JSON::Any)
      budget = Amber::Router::Parsers::ParamBudget.new(limits)
      params.each { |key, value| budget.admit!(key, value) }
      parse_admitted_params(params, budget)
    end

    # Nests params that *budget* has already admitted, such as the router's
    # cached parse of this request's query string or body. Counts are not
    # charged again; indices, depth and padding are checked against the same
    # budget so they stay cumulative for the request.
    def self.parse_admitted_params(params : HTTP::Params | Hash(String, String) | URI::Params, budget : Amber::Router::Parsers::ParamBudget) : Hash(String, JSON::Any)
      result = {} of String => JSON::Any

      params.each do |key, value|
        # The key is checked, and its array slot reserved, before the value is
        # parsed.
        set_nested_value_internal(result, key, budget) { parse_value(value) }
      end

      result
    end

    # Handle nested parameter keys like user[profile][name].
    #
    # Pass the same *budget* for every parameter of one request so that its
    # cumulative limits apply.
    def self.set_nested_value(hash : Hash(String, JSON::Any), key : String, value : String | JSON::Any, budget : Amber::Router::Parsers::ParamBudget = Amber::Router::Parsers::ParamBudget.new)
      # A string value is parsed only after its key is checked.
      set_nested_value_internal(hash, key, budget) { value.is_a?(String) ? parse_value(value) : value }
      nil
    end

    # Sets the value the block returns at nested *key*, checking the key and
    # reserving its array slot first, so a rejected key never reads or parses
    # its value (such as an uploaded file). Returns whether the block ran;
    # it does not run for a key that conflicts with an earlier value's type.
    def self.set_nested_value(hash : Hash(String, JSON::Any), key : String, budget : Amber::Router::Parsers::ParamBudget, & : -> JSON::Any) : Bool
      set_nested_value_internal(hash, key, budget) { yield }
    end

    # Sets or appends an array returned by the block at nested *key*, enforcing
    # *budget* including the array container's depth before the block runs.
    # For keys ending in `[]`, appends into an existing array or creates an
    # empty one without overwriting non-array values; bracket-only keys such as
    # `[]` stay plain keys.
    def self.set_nested_array(hash : Hash(String, JSON::Any), key : String, budget : Amber::Router::Parsers::ParamBudget, & : -> Array(JSON::Any)) : Bool
      budget.check_key_shape!(key)
      is_append = key.ends_with?("[]")
      parts, has_brackets = parse_nested_key(key)
      parts.skip(1).each { |part| budget.check_segment!(part) } if has_brackets

      if parts.empty?
        budget.check_depth!(2)
        hash[key] = JSON::Any.new(yield)
        return true
      end

      budget.check_depth!((parts.size + 1).to_u32)

      # Use the same literal key as set_nested_value for the first upload.
      if !is_append && parts.size == 1
        hash[key] = JSON::Any.new(yield)
        return true
      end

      container = resolve_nested_container(hash, parts, has_brackets, budget)
      return false unless container

      final_part = parts.last
      if is_append
        case container
        when Hash(String, JSON::Any)
          container[final_part] ||= JSON::Any.new([] of JSON::Any)
          array = container[final_part].as_a?
          return false unless array
          array.concat(yield)
        when Array(JSON::Any)
          return false unless FormKey.digits?(final_part)
          slot = budget.reserve_array_slot!(container, final_part, JSON::Any.new(nil))
          container[slot] = JSON::Any.new([] of JSON::Any) if container[slot].raw.nil?
          array = container[slot].as_a?
          return false unless array
          array.concat(yield)
        end
      else
        case container
        when Hash(String, JSON::Any)
          container[final_part] = JSON::Any.new(yield)
        when Array(JSON::Any)
          return false unless FormKey.digits?(final_part)
          slot = budget.reserve_array_slot!(container, final_part, JSON::Any.new(nil))
          container[slot] = JSON::Any.new(yield)
        end
      end
      true
    end

    # Internal implementation for nested value setting
    private def self.set_nested_value_internal(hash : Hash(String, JSON::Any), key : String, budget : Amber::Router::Parsers::ParamBudget, & : -> JSON::Any) : Bool
      budget.check_key_shape!(key)
      is_append = key.ends_with?("[]")
      parts, has_brackets = parse_nested_key(key)
      # Only bracketed segments are indices; the base name, and dot-separated
      # names, are plain fields such as `-1`.
      parts.skip(1).each { |part| budget.check_segment!(part) } if has_brackets

      # Keys made only of brackets name no segment and stay plain keys.
      if parts.empty?
        hash[key] = yield
        return true
      end

      # Trailing `[]` adds an array container level on top of the named segments.
      budget.check_depth!((parts.size + 1).to_u32) if is_append

      if !is_append && parts.size == 1
        hash[key] = yield
        return true
      end

      container = resolve_nested_container(hash, parts, has_brackets, budget)
      return false unless container

      final_part = parts.last
      if is_append
        case container
        when Hash(String, JSON::Any)
          container[final_part] ||= JSON::Any.new([] of JSON::Any)
          array = container[final_part].as_a?
          return false unless array
          array << yield
        when Array(JSON::Any)
          return false unless FormKey.digits?(final_part)
          slot = budget.reserve_array_slot!(container, final_part, JSON::Any.new(nil))
          container[slot] = JSON::Any.new([] of JSON::Any) if container[slot].raw.nil?
          array = container[slot].as_a?
          return false unless array
          array << yield
        end
      else
        case container
        when Hash(String, JSON::Any)
          container[final_part] = yield
        when Array(JSON::Any)
          return false unless FormKey.digits?(final_part)
          slot = budget.reserve_array_slot!(container, final_part, JSON::Any.new(nil))
          container[slot] = yield
        end
      end
      true
    end

    private def self.resolve_nested_container(
      hash : Hash(String, JSON::Any),
      parts : Array(String),
      has_brackets : Bool,
      budget : Amber::Router::Parsers::ParamBudget,
    ) : Hash(String, JSON::Any) | Array(JSON::Any) | Nil
      current : Hash(String, JSON::Any) | Array(JSON::Any) = hash

      parts[0..-2].each_with_index do |part, index|
        next_is_array = has_brackets && FormKey.digits?(parts[index + 1])

        case current
        when Hash(String, JSON::Any)
          if next_is_array
            current[part] ||= JSON::Any.new([] of JSON::Any)
            array = current[part].as_a?
            return nil unless array
            current = array
          else
            current[part] ||= JSON::Any.new({} of String => JSON::Any)
            nested = current[part].as_h?
            return nil unless nested
            current = nested
          end
        when Array(JSON::Any)
          return nil unless FormKey.digits?(part)
          slot = budget.reserve_array_slot!(current, part, JSON::Any.new(nil))
          if next_is_array
            current[slot] = JSON::Any.new([] of JSON::Any) if current[slot].raw.nil?
            nested_array = current[slot].as_a?
            return nil unless nested_array
            current = nested_array
          else
            current[slot] = JSON::Any.new({} of String => JSON::Any) if current[slot].raw.nil?
            nested = current[slot].as_h?
            return nil unless nested
            current = nested
          end
        end
      end

      current
    end

    # Parse nested keys handling both brackets and dots.
    # Returns the parsed segments and whether bracket syntax was present.
    private def self.parse_nested_key(key : String) : {Array(String), Bool}
      # Split on brackets and remove empty parts
      has_brackets = key.includes?('[') || key.includes?(']')
      parts = FormKey.segments(key)

      # Only split on dots when the key contains no bracket characters; keys
      # like `user.tags[]` stay `["user.tags"]` instead of leaking literal `[]`
      # or treating dot-separated segments as array indices.
      if !has_brackets && parts.size == 1 && key.includes?('.')
        return {key.split('.'), false}
      end

      {parts, has_brackets}
    end

    # Preserves numeric text until the field type is known. Converting
    # here loses leading zeroes, trailing decimal places and precision.
    # Boolean literals and embedded containers keep their existing behavior.
    def self.parse_value(value : String) : JSON::Any
      # Try boolean
      return JSON::Any.new(true) if value == "true"
      return JSON::Any.new(false) if value == "false"

      # Try JSON
      if value.starts_with?("{") || value.starts_with?("[")
        begin
          return JSON.parse(value)
        rescue
          # Not valid JSON, treat as string
        end
      end

      # Default to string
      JSON::Any.new(value)
    end

    # Flatten nested hash to query string
    def self.to_query_string(data : Hash(String, JSON::Any), prefix : String? = nil) : String
      params = [] of String

      data.each do |key, value|
        full_key = prefix ? "#{prefix}[#{key}]" : key

        case value.raw
        when Hash
          if nested = value.as_h?
            params << to_query_string(nested, full_key)
          end
        when Array
          if array = value.as_a?
            array.each do |item|
              params << "#{full_key}[]=#{URI.encode_www_form(item.to_s)}"
            end
          end
        else
          params << "#{full_key}=#{URI.encode_www_form(value.to_s)}"
        end
      end

      params.join("&")
    end
  end
end
