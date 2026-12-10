module Amber::Contract
  # Enforces the contracts written on a type's method parameters.
  #
  # Include it once, in the class, struct or module whose methods carry
  # `Amber::Contract::Range` or `Amber::Contract::Size` on their parameters.
  # Once the program is complete, every contracted method is wrapped:
  # instance methods, class methods (`def self.x`) and `initialize`, in the
  # type and, for a class, in each of its subclasses. The wrapper checks each bounded
  # argument, raises `Amber::Contract::BoundaryError` for one outside its
  # bound, and otherwise runs the method as written (`previous_def`). The
  # type also answers `list_of_method_contracts`, its contracts as data,
  # which the generated documentation and schemas read.
  #
  # Each contract is checked when the program compiles. These do not
  # compile, each with a message naming the method and the parameter:
  # - a `Range` without an integer `min` and `max`, or with `min` above `max`;
  # - a `Size` without `min`, `max` and a `unit` of `"bytes"`, `"characters"`
  #   or `"elements"`, or with a negative `min` or `min` above `max`;
  # - a contracted parameter whose type admits nil and whose contract has no
  #   `nil_means`;
  # - an `Unbounded` without both `reason` and `example`;
  # - a literal default value outside its parameter's bound;
  # - a contract on a method that takes a block, a splat or named-only
  #   parameters, or that uses `forall`;
  # - a subclass method that overrides a contracted method without
  #   restating its contract.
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
        ::Amber::Contract.enforce_contracts(\{{ @type.name(generic_args: false) }})
        \{% list_of_signatures = [] of Nil %}
        \{% for group in [{@type.methods, false}, {@type.class.methods, true}] %}
          \{% for method in group[0] %}
            \{% if method.args.any? { |arg| arg.annotation(::Amber::Contract::Range) || arg.annotation(::Amber::Contract::Size) } %}
              \{% list_of_signatures << {group[1], method.name, method.args.map(&.name.stringify)} %}
            \{% end %}
          \{% end %}
        \{% end %}
        \{% list_of_targets = [] of Nil %}
        \{% if @type.class? %}
          \{% list_of_targets = @type.all_subclasses %}
        \{% elsif @type.module? %}
          \{% for includer in @type.includers %}
            \{% if includer.class? %}
              \{% list_of_targets = list_of_targets + [includer] + includer.all_subclasses %}
            \{% end %}
          \{% end %}
        \{% end %}
        \{% for target in list_of_targets.uniq %}
          \{% has_own_contract = false %}
          \{% for group in [{target.methods, false}, {target.class.methods, true}] %}
            \{% for method in group[0] %}
              \{% is_contracted = method.args.any? { |arg| arg.annotation(::Amber::Contract::Range) || arg.annotation(::Amber::Contract::Size) } %}
              \{% has_own_contract = true if is_contracted %}
              \{% if !is_contracted && list_of_signatures.includes?({group[1], method.name, method.args.map(&.name.stringify)}) %}
                \{% method.raise "Amber::Contract: #{target}#{(group[1] ? "." : "#").id}#{method.name} overrides a contracted method of #{@type} without restating its contract" %}
              \{% end %}
            \{% end %}
          \{% end %}
          \{% if has_own_contract %}
            class ::\{{ target.name }}
              ::Amber::Contract.enforce_contracts(::\{{ target.name(generic_args: false) }})
            end
          \{% end %}
        \{% end %}
      end
    end
  end

  # :nodoc:
  # Checks and wraps each contracted method of *type* (its own methods, not
  # inherited ones) and defines `list_of_method_contracts`. Called by
  # `Enforced` once the program is complete.
  macro enforce_contracts(type)
    {% resolved = type.resolve %}
    {% list_of_contracted = [] of Nil %}
    {% for group in [{resolved.methods, false}, {resolved.class.methods, true}] %}
      {% is_class_method = group[1] %}
      {% for method in group[0] %}
        {% bounded = method.args.select { |arg| arg.annotation(::Amber::Contract::Range) || arg.annotation(::Amber::Contract::Size) } %}
        # The `self.new` the compiler writes for each `initialize` takes the
        # same parameters and carries their annotations; the `initialize` is
        # the one wrapped, and it guards that `new` too.
        {% if is_class_method && method.name == "new" && resolved.methods.any? { |other| other.name == "initialize" && other.args.map(&.name.stringify) == method.args.map(&.name.stringify) } %}
          {% bounded = [] of Nil %}
        {% end %}
        {% for arg in method.args %}
          {% unbounded = arg.annotation(::Amber::Contract::Unbounded) %}
          {% if unbounded && !(unbounded[:reason] && unbounded.named_args.keys.includes?(:example.id)) %}
            {% arg.raise "Amber::Contract: #{resolved}##{method.name} *#{arg.name}*: Unbounded needs reason and example" %}
          {% end %}
        {% end %}
        {% unless bounded.empty? %}
          {% label = method.name == "initialize" ? "#{resolved}.new" : (is_class_method ? "#{resolved}.#{method.name}" : "#{resolved}##{method.name}") %}
          {% if method.block_arg || method.accepts_block? %}
            {% method.raise "Amber::Contract: #{label.id} takes a block; contracts cover methods without blocks only" %}
          {% end %}
          {% if method.splat_index || method.double_splat %}
            {% method.raise "Amber::Contract: #{label.id} takes a splat or named-only parameters; contracts cover plain parameters only" %}
          {% end %}
          {% unless method.free_vars.empty? %}
            {% method.raise "Amber::Contract: #{label.id} uses forall; contracts cover methods with concrete parameter types only" %}
          {% end %}

          {% for arg in method.args %}
            {% range = arg.annotation(::Amber::Contract::Range) %}
            {% size = arg.annotation(::Amber::Contract::Size) %}
            {% unbounded = arg.annotation(::Amber::Contract::Unbounded) %}
            {% restriction = arg.restriction.stringify %}
            {% nilable = restriction.ends_with?("?") || restriction.includes?("Nil") %}
            {% default = arg.default_value %}
            {% base_type = restriction.gsub(/ \| ::Nil|::Nil \| | \| Nil|Nil \| |\?|^::/, "") %}
            {% if range && !%w(Int8 Int16 Int32 Int64 Int128 UInt8 UInt16 UInt32 UInt64 UInt128).includes?(base_type) %}
              {% arg.raise "Amber::Contract: #{label.id} *#{arg.name}*: Range covers integer parameters; #{base_type.id} is not one" %}
            {% end %}
            {% if range %}
              {% unless range[:min].is_a?(NumberLiteral) && range[:max].is_a?(NumberLiteral) && ![:f32, :f64].includes?(range[:min].kind) && ![:f32, :f64].includes?(range[:max].kind) %}
                {% arg.raise "Amber::Contract: #{label.id} *#{arg.name}*: Range needs integer min and max" %}
              {% end %}
              {% if range[:min] > range[:max] %}
                {% arg.raise "Amber::Contract: #{label.id} *#{arg.name}*: Range min #{range[:min]} is above max #{range[:max]}" %}
              {% end %}
              {% if default.is_a?(NumberLiteral) && (default < range[:min] || default > range[:max]) %}
                {% arg.raise "Amber::Contract: #{label.id} *#{arg.name}*: the default #{default} is outside #{range[:min]}..#{range[:max]}" %}
              {% end %}
            {% end %}
            {% if size %}
              {% unless size[:min].is_a?(NumberLiteral) && size[:max].is_a?(NumberLiteral) && ["bytes", "characters", "elements"].includes?(size[:unit]) %}
                {% arg.raise "Amber::Contract: #{label.id} *#{arg.name}*: Size needs min, max and a unit of \"bytes\", \"characters\" or \"elements\"" %}
              {% end %}
              {% if size[:unit] == "elements" && !(base_type.starts_with?("Array(") && size.named_args.keys.includes?(:example_element.id)) %}
                {% arg.raise "Amber::Contract: #{label.id} *#{arg.name}*: an elements Size covers an Array parameter and needs example_element" %}
              {% end %}
              {% if size[:min] < 0 || size[:min] > size[:max] %}
                {% arg.raise "Amber::Contract: #{label.id} *#{arg.name}*: Size needs 0 <= min <= max, got #{size[:min]}..#{size[:max]}" %}
              {% end %}
              {% if default.is_a?(StringLiteral) %}
                {% default_size = size[:unit] == "bytes" ? default.bytesize : default.size %}
                {% if default_size < size[:min] || default_size > size[:max] %}
                  {% arg.raise "Amber::Contract: #{label.id} *#{arg.name}*: the default is #{default_size} #{size[:unit].id}, outside #{size[:min]} to #{size[:max]}" %}
                {% end %}
              {% end %}
            {% end %}
            {% if (range || size) && nilable && !(range || size)[:nil_means] %}
              {% arg.raise "Amber::Contract: #{label.id} *#{arg.name}* admits nil; say what nil means with nil_means" %}
            {% end %}
          {% end %}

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
          {% if method.visibility == :private %}private{% elsif method.visibility == :protected %}protected{% end %} def {% if is_class_method %}self.{% end %}{{ method.name }}({{ method.args.splat }}){% if method.return_type %} : {{ method.return_type }}{% end %}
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
    {% end %}

    # The contracts of this type's own contracted methods, as data.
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
