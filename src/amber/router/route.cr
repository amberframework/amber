require "./scope"

module Amber
  struct Route
    property :handler, :action, :verb, :resource, :valve, :params, :scope, :controller, :constraints, :name
    property request_constraint : Router::Constraint?
    # Each route parameter's rule, keyed by parameter name.
    @constraints : Hash(String, Router::ParamConstraint)

    def initialize(@verb : String,
                   @resource : String,
                   @handler : HTTP::Server::Context ->,
                   @action : Symbol = :index,
                   @valve : Symbol = :web,
                   scope : Router::Scope = Router::Scope.new,
                   @controller : String = "",
                   constraints : Hash | NamedTuple = {} of String => Router::ParamConstraint,
                   @name : Symbol? = nil,
                   @request_constraint : Router::Constraint? = nil)
      @scope = scope.dup
      @params = {} of String => String
      @constraints = Router::ParamConstraints.normalize(constraints)
    end

    def to_json
      JSON.build do |json|
        json.object do
          json.field "verb", verb
          json.field "controller", controller
          json.field "action", action.to_s
          json.field "valve", valve.to_s
          json.field "scope", scope.to_s
          json.field "resource", resource
          json.field "name", name.to_s if name
          json.field "constraints" do
            json.object do
              constraints.each do |key, value|
                json.field key, value.to_s
              end
            end
          end
        end
      end
    end

    def trail
      "#{verb.to_s.downcase}#{scope}#{resource}"
    end

    def call(context)
      handler.call(context)
    end

    # Substitutes `:param` placeholders in the scoped route path using *params*,
    # returning the expanded path and the remaining unconsumed parameters.
    #
    # A name may hold any character the router accepts (`:post-id`, `:2fa`,
    # `:año`). Each placeholder takes the longest name in *params* that ends at
    # a name boundary, so `:id` never replaces the start of `:id_type`, and
    # `/:year-:month` takes both values. Replacement values are not re-scanned.
    def substitute_keys_in_path(params : Hash(String, String)? = nil) : Tuple(String, Hash(String, String)?)
      template = "#{scope}#{resource}"
      return {template, params} if params.nil? || params.empty? || !template.includes?(':')

      consumed_keys = Set(String).new
      result = String.build(template.bytesize) do |io|
        reader = Char::Reader.new(template)
        previous_char : Char? = nil
        while reader.has_next?
          char = reader.current_char
          reader.next_char
          if char == ':' && placeholder_boundary?(previous_char) && (param_name = parameter_name_at(template, reader.pos, params))
            io << params[param_name]
            consumed_keys << param_name
            reader.pos += param_name.bytesize
            # Another placeholder may follow at once, as in `:major:minor`.
            previous_char = nil
          else
            io << char
            previous_char = char
          end
        end
      end

      consumed_keys.each { |key| params.delete(key) }
      {result, params}
    end

    private def placeholder_boundary?(previous_char : Char?) : Bool
      previous_char.nil? || !word_char?(previous_char)
    end

    # Returns the longest key of *params* that starts at byte *name_start* of
    # *template* and ends at the end of its path segment or before a character
    # that is not a letter, digit or `_`.
    private def parameter_name_at(template : String, name_start : Int32, params : Hash(String, String)) : String?
      name = template.byte_slice(name_start).each_char.take_while { |char| !char.in?('/', '(', ')') }.join
      until name.empty?
        return name if params.has_key?(name)
        name = name.rstrip { |char| word_char?(char) }.rchop
      end
    end

    private def word_char?(char : Char) : Bool
      char.alphanumeric? || char.mark? || char == '_'
    end
  end
end
