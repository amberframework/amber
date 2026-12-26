# Extension to Router DSL to support Schema annotations
module Amber::DSL
  # Extended Router that processes Schema annotations
  # This is identical to the regular Router but adds Schema annotation processing
  class SchemaRouter
    getter router : Amber::Router::Router
    getter valve : Symbol
    getter scope : Amber::Router::Scope
    @_active_constraint : Amber::Router::Constraint? = nil

    def initialize(@router, @valve, @scope)
    end

    def active_constraint : Amber::Router::Constraint?
      @_active_constraint
    end

    RESOURCES = [:get, :post, :put, :patch, :delete, :options, :head, :trace, :connect]

    # Enhanced route macro that works exactly like the regular router
    # Schema annotation processing happens inside the controller
    macro route(verb, resource, controller, action, constraints = {} of String => Amber::Router::ParamConstraint, route_name = nil, file = __FILE__, line = __LINE__, companion = false)
      {% if companion && verb == :options %}
      # The OPTIONS route a verb line draws beside its own answers from the
      # route table and never runs the action the line names.
      %drawing_router = router
      %handler = ->(context : HTTP::Server::Context){
        Amber::Router::AnswerOptionsFromRoutes.new(%drawing_router, context).perform
      }
      {% else %}
      %handler = ->(context : HTTP::Server::Context){
        controller = {{controller.id}}.new(context)
        controller.run_before_filter({{action}}) unless context.content
        unless context.content
          action_result = controller.{{ action.id }}
          # An action that halts (`halt!`, `redirect_to`) has written the
          # body already; its return value is the status code, not the body.
          context.content ||= action_result.to_s
          controller.run_after_filter({{action}})
        end
      }
      {% end %}
      %verb = {{verb.upcase.id.stringify}}
      %route = Amber::Route.new(
        %verb, {{resource}}, %handler, {{action}}, valve, scope, "{{controller.id}}", {{constraints}},
        {% if route_name %}{{route_name}}{% else %}nil{% end %},
        active_constraint
      )

      router.add(%route, {{file}}, {{line}}, {{companion}})

      # Store route metadata for OpenAPI generation
      store_route_metadata({{controller.id.stringify}}, {{action.id.stringify}}, %verb, "#{%route.scope}#{%route.resource}")
    end

    # Store route metadata for OpenAPI documentation generation
    private def store_route_metadata(controller_name : String, action_name : String, verb : String, path : String)
      # This will be used by OpenAPI generator
      Amber::Schema::RouteRegistry.add_route({
        controller: controller_name,
        action:     action_name,
        verb:       verb,
        path:       path,
      })
    end

    macro namespace(scoped_namespace)
      scope.push({{scoped_namespace}})
      begin
        {{yield}}
      ensure
        scope.pop
      end
    end

    # Scopes all routes defined in the block to require the given constraint.
    def constraint(constraint_object : Amber::Router::Constraint, &)
      previous_constraint = @_active_constraint
      # An inner block narrows the outer one: a route in both must meet both.
      @_active_constraint = if previous_constraint
                              Amber::Router::Constraints::All.new([previous_constraint, constraint_object] of Amber::Router::Constraint)
                            else
                              constraint_object
                            end
      begin
        with self yield
      ensure
        @_active_constraint = previous_constraint
      end
    end

    # API versioning macro
    macro api_version(version, strategy = :url, prefix = "", header = "Api-Version", media_type = "application/vnd.amber")
      {% if strategy == :url %}
        namespace "{{prefix.id}}/{{version.id}}" do
          {{yield}}
        end
      {% elsif strategy == :header %}
        constraint(Amber::Router::Constraints::Header.new({{header}}, {{version}})) do
          {{yield}}
        end
      {% elsif strategy == :media_type %}
        constraint(Amber::Router::Constraints::Accept.new({{media_type}}, {{version}})) do
          {{yield}}
        end
      {% end %}
    end

    {% for verb in RESOURCES %}
      macro {{verb.id}}(resource, controller, action, constraints = {} of String => Amber::Router::ParamConstraint, route_name = nil, file = __FILE__, line = __LINE__)
        route {{verb}}, \{{resource}}, \{{controller}}, \{{action}}, \{{constraints}}, \{{route_name}}, \{{file}}, \{{line}}
        {% if verb == :get %}
        route :head, \{{resource}}, \{{controller}}, \{{action}}, \{{constraints}}, nil, \{{file}}, \{{line}}, true
        {% end %}
        {% if ![:trace, :connect, :options, :head].includes? verb %}
        route :options, \{{resource}}, \{{controller}}, \{{action}}, \{{constraints}}, nil, \{{file}}, \{{line}}, true
        {% end %}
      end
    {% end %}

    # Draws the RESTful routes for *resource* (all seven actions, or those
    # *only* names or *except* leaves out). Routes drawn in the block are
    # scoped under the resource's path, as `namespace` scopes them, and are
    # drawn before the resource's own routes, so `get "/profile"` in the
    # block answers `/<resource>/profile` instead of `:show` taking it as
    # an id. Slashes at the ends of *resource* are dropped and repeated ones
    # count once, so `"users"`, `"/users"`, `"users/"` and `:users` draw the
    # same routes. A name of nothing else draws them at the current path.
    # *constraints* goes to the resource's own routes, not to the block's.
    macro resources(resource, controller, only = nil, except = nil, constraints = {} of String => Amber::Router::ParamConstraint, file = __FILE__, line = __LINE__, &block)
      # The resource's path: empty, or one slash before each part of the name.
      {% name = resource.id.stringify.split("/").reject(&.empty?).join("/") %}
      {% base = name.empty? ? "" : "/#{name.id}" %}
      {% if block %}
        namespace {{base}} do
          {{block.body}}
        end
      {% end %}
      {% actions = [:index, :new, :create, :show, :edit, :update, :destroy] %}

      {% if only %}
        {% actions = only %}
      {% elsif except %}
        {% actions = actions.reject { |i| except.includes? i } %}
      {% end %}

      {% for action in actions %}
        define_action({{base}}, {{controller}}, {{action}}, {{constraints}}, {{file}}, {{line}})
      {% end %}
    end

    private macro define_action(path, controller, action, constraints = {} of String => Amber::Router::ParamConstraint, file = __FILE__, line = __LINE__)
      {% index_path = path.empty? ? "/" : path %}
      {% if action == :index %}
        get {{index_path}}, {{controller}}, :index, {{constraints}}, nil, {{file}}, {{line}}
      {% elsif action == :show %}
        get "{{path.id}}/:id", {{controller}}, :show, {{constraints}}, nil, {{file}}, {{line}}
      {% elsif action == :new %}
        get "{{path.id}}/new", {{controller}}, :new, {{constraints}}, nil, {{file}}, {{line}}
      {% elsif action == :edit %}
        get "{{path.id}}/:id/edit", {{controller}}, :edit, {{constraints}}, nil, {{file}}, {{line}}
      {% elsif action == :create %}
        post {{index_path}}, {{controller}}, :create, {{constraints}}, nil, {{file}}, {{line}}
      {% elsif action == :update %}
        put "{{path.id}}/:id", {{controller}}, :update, {{constraints}}, nil, {{file}}, {{line}}
        patch "{{path.id}}/:id", {{controller}}, :update, {{constraints}}, nil, {{file}}, {{line}}
      {% elsif action == :destroy %}
        delete "{{path.id}}/:id", {{controller}}, :destroy, {{constraints}}, nil, {{file}}, {{line}}
      {% else %}
        {% raise "Invalid route action '#{action}'" %}
      {% end %}
    end

    # Declares a WebSocket endpoint at *path*, prefixed by any enclosing
    # `namespace`, scoped `routes`, or URL-based `api_version`. Inside a
    # `constraint` block, a handshake that fails the constraint gets a 404.
    def websocket(path : String, app_socket : Amber::WebSockets::ClientSocket.class) : Amber::WebSockets::Server::Handler
      socket_handler = Amber::WebSockets::Server.create_endpoint(scoped_websocket_path(path), app_socket)
      if constraint = @_active_constraint
        Amber::Server.router.constrain_socket_route(socket_handler, constraint)
      end
      socket_handler
    end

    private def scoped_websocket_path(path : String) : String
      prefix = scope.to_s
      return path if prefix.empty?
      raw_path = path.empty? ? prefix : "#{prefix.rstrip('/')}/#{path.lstrip('/')}"
      collapse_repeated_slashes(raw_path)
    end

    private def collapse_repeated_slashes(path : String) : String
      return path unless path.includes?("//")

      String.build(path.bytesize) do |io|
        previous_slash = false
        path.each_char do |char|
          if char == '/'
            io << char unless previous_slash
            previous_slash = true
          else
            io << char
            previous_slash = false
          end
        end
      end
    end
  end
end

# Route registry for storing metadata
module Amber::Schema
  class RouteRegistry
    class_property routes = [] of NamedTuple(controller: String, action: String, verb: String, path: String)

    def self.add_route(route_info)
      @@routes << route_info unless @@routes.includes?(route_info)
    end

    def self.clear
      @@routes.clear
    end

    def self.all
      @@routes
    end

    def self.find_by_controller(controller_name : String)
      @@routes.select { |r| r[:controller] == controller_name }
    end

    def self.find_by_action(controller_name : String, action_name : String)
      @@routes.find { |r| r[:controller] == controller_name && r[:action] == action_name }
    end
  end
end
