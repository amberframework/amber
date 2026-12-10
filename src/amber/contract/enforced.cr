module Amber::Contract
  # Enforces the contracts written on a type's method parameters.
  #
  # Include it in a class or module whose methods carry
  # `Amber::Contract::Range` or `Amber::Contract::Size` on their parameters.
  # Once the type is complete, every contracted method is wrapped: the
  # wrapper checks each bounded argument, raises
  # `Amber::Contract::BoundaryError` for one outside its bound, and otherwise
  # runs the method as written (`previous_def`). The type also answers
  # `list_of_method_contracts`, the contracts as data, which the generated
  # documentation and schemas read.
  #
  # ```
  # class Compression
  #   include Amber::Contract::Enforced
  #
  #   def initialize(@[Amber::Contract::Range(min: -1, max: 9)] level : Int8 = -1)
  #   end
  # end
  #
  # Compression.new(level: 10) # raises Amber::Contract::BoundaryError
  # ```
  module Enforced
    macro included
      macro finished
        ::Amber::Contract.enforce_contracts(\{{ @type }})
      end
    end
  end

  # :nodoc:
  # Wraps each contracted method of *type* and defines
  # `list_of_method_contracts`. Called by `Enforced` once *type* is complete.
  macro enforce_contracts(type)
    {% resolved = type.resolve %}
    {% list_of_contracted = [] of Nil %}
    {% for method in resolved.methods %}
      {% bounded = method.args.select { |arg| arg.annotation(::Amber::Contract::Range) || arg.annotation(::Amber::Contract::Size) } %}
      {% unless bounded.empty? %}
        {% if method.block_arg || method.splat_index || method.double_splat %}
          {% method.raise "Amber::Contract: #{resolved}##{method.name} takes a block or a splat; contracts cover plain parameters only" %}
        {% end %}
        {% label = method.name == "initialize" ? "#{resolved}.new" : "#{resolved}##{method.name}" %}
        {% list_of_contracted << {method, label} %}

        {% if method.doc != "" %}
          {{ method.doc.lines.map { |line| "# " + line }.join("\n").id }}
          #
        {% end %}
        # Boundaries (stated by its contract and enforced before it runs):
        {% for arg in method.args %}
          {% range = arg.annotation(::Amber::Contract::Range) %}
          {% size = arg.annotation(::Amber::Contract::Size) %}
          {% unbounded = arg.annotation(::Amber::Contract::Unbounded) %}
          {% if range %}
            # - *{{ arg.name }}* (`{{ arg.restriction }}`): {{ range[:min] }} to {{ range[:max] }}{% if range[:nil_means] %}, or nil: {{ range[:nil_means].id }}{% end %}.
          {% elsif size %}
            # - *{{ arg.name }}* (`{{ arg.restriction }}`): {{ size[:min] }} to {{ size[:max] }} {{ size[:unit].id }}{% if size[:nil_means] %}, or nil: {{ size[:nil_means].id }}{% end %}.
          {% elsif unbounded %}
            # - *{{ arg.name }}* (`{{ arg.restriction }}`): any value; {{ unbounded[:reason].id }}.
          {% end %}
        {% end %}
        # A value outside its bound raises `Amber::Contract::BoundaryError`.
        {% if method.visibility == :private %}private{% elsif method.visibility == :protected %}protected{% end %} def {{ method.name }}({{ method.args.splat }}){% if method.return_type %} : {{ method.return_type }}{% end %}
          {% for arg in bounded %}
            {% range = arg.annotation(::Amber::Contract::Range) %}
            {% size = arg.annotation(::Amber::Contract::Size) %}
            %value{arg.name} = {{ arg.internal_name }}
            unless %value{arg.name}.nil?
              {% if range %}
                unless {{ range[:min] }} <= %value{arg.name} <= {{ range[:max] }}
                  raise ::Amber::Contract::BoundaryError.new({{ label }}, {{ arg.name.stringify }}, "in {{ range[:min] }}..{{ range[:max] }}", %value{arg.name}.to_s)
                end
              {% else %}
                {% if size[:unit] == "bytes" %}
                  %size{arg.name} = %value{arg.name}.bytesize
                {% else %}
                  %size{arg.name} = %value{arg.name}.size
                {% end %}
                unless {{ size[:min] }} <= %size{arg.name} <= {{ size[:max] }}
                  raise ::Amber::Contract::BoundaryError.new({{ label }}, {{ arg.name.stringify }}, "{{ size[:min] }} to {{ size[:max] }} {{ size[:unit].id }}", "#{%size{arg.name}} {{ size[:unit].id }}")
                end
              {% end %}
            end
          {% end %}
          previous_def
        end
      {% end %}
    {% end %}

    # The contracts of this type's contracted methods, as data.
    def self.list_of_method_contracts : Array(::Amber::Contract::MethodContract)
      [
        {% for entry in list_of_contracted %}
          {% method = entry[0] %}
          ::Amber::Contract::MethodContract.new({{ entry[1] }}, [
            {% for arg in method.args %}
              {% range = arg.annotation(::Amber::Contract::Range) %}
              {% size = arg.annotation(::Amber::Contract::Size) %}
              {% unbounded = arg.annotation(::Amber::Contract::Unbounded) %}
              {% if range %}
                ::Amber::Contract::ParameterContract.new({{ arg.name.stringify }}, {{ arg.restriction.stringify }}, ::Amber::Contract::BoundaryKind::Range,
                  minimum: {{ range[:min] }}.to_i64, maximum: {{ range[:max] }}.to_i64, nil_means: {{ range[:nil_means] }}),
              {% elsif size %}
                ::Amber::Contract::ParameterContract.new({{ arg.name.stringify }}, {{ arg.restriction.stringify }}, ::Amber::Contract::BoundaryKind::Size,
                  minimum: {{ size[:min] }}.to_i64, maximum: {{ size[:max] }}.to_i64, unit: {{ size[:unit] }}, nil_means: {{ size[:nil_means] }}),
              {% elsif unbounded %}
                ::Amber::Contract::ParameterContract.new({{ arg.name.stringify }}, {{ arg.restriction.stringify }}, ::Amber::Contract::BoundaryKind::Unbounded,
                  reason: {{ unbounded[:reason] }}),
              {% end %}
            {% end %}
          ] of ::Amber::Contract::ParameterContract),
        {% end %}
      ] of ::Amber::Contract::MethodContract
    end
  end
end
