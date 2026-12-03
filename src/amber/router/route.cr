require "./scope"

module Amber
  struct Route
    property :handler, :action, :verb, :resource, :valve, :params, :scope, :controller, :constraints, :name
    property request_constraint : Router::Constraint?
    # The routes file and line that drew this route, for tools that point back
    # to it. Empty and 0 for a route built outside the routing DSL.
    getter declared_in_file : String
    getter declared_on_line : Int32
    # True for the HEAD and OPTIONS routes that a `get`, `post` (and so on)
    # line draws on its own, beside the route the line names.
    getter? drawn_as_companion : Bool
    # Each route parameter's rule, keyed by parameter name.
    @constraints : Hash(String, Router::ParamConstraint)

    def initialize(@verb : String,
                   @resource : String,
                   @handler : HTTP::Server::Context ->,
                   @action : Symbol = :index,
                   @valve : Symbol = :web,
                   @scope : Router::Scope = Router::Scope.new,
                   @controller : String = "",
                   constraints : Hash | NamedTuple = {} of String => Router::ParamConstraint,
                   @name : Symbol? = nil,
                   @request_constraint : Router::Constraint? = nil,
                   @declared_in_file : String = "",
                   @declared_on_line : Int32 = 0,
                   @drawn_as_companion : Bool = false)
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

    def substitute_keys_in_path(params : Hash(String, String)? = nil)
      result = scope.to_s + resource.dup
      if !params.nil?
        params.each do |k, v|
          if result.includes?(":#{k}")
            result = result.gsub(":#{k}", v)
            params.delete(k)
          end
        end
      end
      {result, params}
    end
  end
end
