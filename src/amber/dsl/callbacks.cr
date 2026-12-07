module Amber::DSL
  # Declares a controller's before and after filters.
  #
  # Each `before_action` or `after_action` block adds to the filters the
  # controller already has: a subclass runs its parent's filters first, then
  # its own, and a second block in one class runs after the first.
  module Callbacks
    macro before_action
      def before_filters : Nil
        {% if @type.methods.any? { |method| method.name == "before_filters" } %}
          previous_def
        {% elsif @type.ancestors.any? { |ancestor| ancestor.methods.any? { |method| method.name == "before_filters" } } %}
          super
        {% end %}
        filters.register :before do
          {{yield}}
        end
      end
    end

    macro after_action
      def after_filters : Nil
        {% if @type.methods.any? { |method| method.name == "after_filters" } %}
          previous_def
        {% elsif @type.ancestors.any? { |ancestor| ancestor.methods.any? { |method| method.name == "after_filters" } } %}
          super
        {% end %}
        filters.register :after do
          {{yield}}
        end
      end
    end
  end
end
