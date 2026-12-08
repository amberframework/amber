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
    # Placeholders are matched on full identifier boundaries so `:id` never
    # partially replaces `:id_type`, and replacement values are not re-scanned.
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
          if char == ':' && placeholder_boundary?(previous_char) && reader.has_next? && parameter_name_start?(reader.current_char)
            name_start = reader.pos
            while reader.has_next? && parameter_name_char?(reader.current_char)
              reader.next_char
            end
            param_name = template.byte_slice(name_start, reader.pos - name_start)
            if value = params[param_name]?
              io << value
              consumed_keys << param_name
            else
              io << ':'
              io << param_name
            end
            previous_char = param_name[-1]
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
      previous_char.nil? || previous_char == '/' || previous_char == '.' || previous_char == '('
    end

    private def parameter_name_start?(char : Char) : Bool
      char.ascii_letter? || char == '_'
    end

    private def parameter_name_char?(char : Char) : Bool
      char.ascii_alphanumeric? || char == '_'
    end
  end
end
