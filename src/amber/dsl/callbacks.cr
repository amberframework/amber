module Amber::DSL
  # Declares a controller's before and after filters.
  #
  # Each `before_action` or `after_action` block adds to the filters the
  # controller already has; a subclass keeps its parent's filters.
  #
  # Filters run in groups. Before filters run every `all` filter, then every
  # `except` filter, then every `only` filter. After filters run `only`, then
  # `except`, then `all`. Within each group, for before and after filters
  # alike, the parent's filters run first, then the subclass's, and a second
  # block in one class runs after the first. So a parent's `only` filter runs
  # after a subclass's `all` filter.
  #
  # A module that declares filters for the controllers that include it
  # declares them inside `macro included`.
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
