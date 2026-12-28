# Extension to Router DSL to support Schema annotations
module Amber::DSL
  # Declares the single resource-name normalization rule and RESTful action
  # table shared by `DSL::Router` and `DSL::SchemaRouter`.
  module ResourceNameRule
    # Path segment separator byte (RFC 3986 section 3.3).
    SEPARATOR_BYTE = '/'.ord.to_u8

    # Collection route path when a resource name contains no non-empty segments.
    ROOT_PATH = "/"

    # Relative path suffixes for non-collection RESTful actions.
    NEW_SEGMENT    = "/new"
    MEMBER_SEGMENT = "/:id"
    EDIT_SEGMENT   = "/:id/edit"

    # Standard RESTful actions drawn by `resources`, in drawn order.
    enum ResourceAction : UInt8
      Index   = 0_u8
      New     = 1_u8
      Create  = 2_u8
      Show    = 3_u8
      Edit    = 4_u8
      Update  = 5_u8
      Destroy = 6_u8

      # Returns the DSL action symbol matching this action.
      def to_symbol : Symbol
        case self
        in Index   then :index
        in New     then :new
        in Create  then :create
        in Show    then :show
        in Edit    then :edit
        in Update  then :update
        in Destroy then :destroy
        end
      end
    end

    # Ordered symbols of the seven standard RESTful actions.
    STANDARD_ACTION_SYMBOLS = {:index, :new, :create, :show, :edit, :update, :destroy}

    # Ordered `ResourceAction` values matching `STANDARD_ACTION_SYMBOLS`.
    STANDARD_ACTIONS = {
      ResourceAction::Index,
      ResourceAction::New,
      ResourceAction::Create,
      ResourceAction::Show,
      ResourceAction::Edit,
      ResourceAction::Update,
      ResourceAction::Destroy,
    }

    # Normalized base prefix and collection index path for one resource name.
    record ResourcePaths, base : String, index : String

    # Returns the normalized path prefix for *raw_name*: `""` when *raw_name*
    # has no non-empty slash-separated segments, otherwise one `'/'` before
    # each non-empty segment (RFC 3986 section 3.3).
    def self.base_path(raw_name : String) : String
      return "" if raw_name.empty?

      String.build(raw_name.bytesize + 1) do |io|
        in_segment = false
        raw_name.each_byte do |byte|
          if byte == SEPARATOR_BYTE
            in_segment = false
          else
            unless in_segment
              io.write_byte(SEPARATOR_BYTE)
              in_segment = true
            end
            io.write_byte(byte)
          end
        end
      end
    end

    # Returns the collection route path for normalized *base*: `"/"` when
    # *base* is empty, otherwise *base*.
    def self.index_path(base : String) : String
      base.empty? ? ROOT_PATH : base
    end

    # Returns both the normalized `base` and `index` paths for *raw_name*.
    def self.paths_for(raw_name : String) : ResourcePaths
      base = base_path(raw_name)
      ResourcePaths.new(base: base, index: index_path(base))
    end

    # Returns the route path drawn for *action* under normalized *paths*.
    def self.action_path(paths : ResourcePaths, action : ResourceAction) : String
      case action
      in ResourceAction::Index, ResourceAction::Create
        paths.index
      in ResourceAction::New
        "#{paths.base}#{NEW_SEGMENT}"
      in ResourceAction::Show, ResourceAction::Update, ResourceAction::Destroy
        "#{paths.base}#{MEMBER_SEGMENT}"
      in ResourceAction::Edit
        "#{paths.base}#{EDIT_SEGMENT}"
      end
    end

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
      %resource_paths = ::Amber::DSL::ResourceNameRule.paths_for({{resource.id.stringify}})
      {% if block %}
        namespace %resource_paths.base do
          {{block.body}}
        end
      {% end %}
      {% actions = ::Amber::DSL::ResourceNameRule::STANDARD_ACTION_SYMBOLS %}

      {% if only %}
        {% actions = only %}
      {% elsif except %}
        {% actions = actions.reject { |i| except.includes? i } %}
      {% end %}

      {% for action in actions %}
        define_action(%resource_paths, {{controller}}, {{action}}, {{constraints}}, {{file}}, {{line}})
      {% end %}
    end

    private macro define_action(paths, controller, action, constraints = {} of String => Amber::Router::ParamConstraint, file = __FILE__, line = __LINE__)
      {% if action == :index %}
        %action_path = ::Amber::DSL::ResourceNameRule.action_path({{paths}}, ::Amber::DSL::ResourceNameRule::ResourceAction::Index)
        get %action_path, {{controller}}, :index, {{constraints}}, nil, {{file}}, {{line}}
      {% elsif action == :show %}
        %action_path = ::Amber::DSL::ResourceNameRule.action_path({{paths}}, ::Amber::DSL::ResourceNameRule::ResourceAction::Show)
        get %action_path, {{controller}}, :show, {{constraints}}, nil, {{file}}, {{line}}
      {% elsif action == :new %}
        %action_path = ::Amber::DSL::ResourceNameRule.action_path({{paths}}, ::Amber::DSL::ResourceNameRule::ResourceAction::New)
        get %action_path, {{controller}}, :new, {{constraints}}, nil, {{file}}, {{line}}
      {% elsif action == :edit %}
        %action_path = ::Amber::DSL::ResourceNameRule.action_path({{paths}}, ::Amber::DSL::ResourceNameRule::ResourceAction::Edit)
        get %action_path, {{controller}}, :edit, {{constraints}}, nil, {{file}}, {{line}}
      {% elsif action == :create %}
        %action_path = ::Amber::DSL::ResourceNameRule.action_path({{paths}}, ::Amber::DSL::ResourceNameRule::ResourceAction::Create)
        post %action_path, {{controller}}, :create, {{constraints}}, nil, {{file}}, {{line}}
      {% elsif action == :update %}
        %action_path = ::Amber::DSL::ResourceNameRule.action_path({{paths}}, ::Amber::DSL::ResourceNameRule::ResourceAction::Update)
        put %action_path, {{controller}}, :update, {{constraints}}, nil, {{file}}, {{line}}
        patch %action_path, {{controller}}, :update, {{constraints}}, nil, {{file}}, {{line}}
      {% elsif action == :destroy %}
        %action_path = ::Amber::DSL::ResourceNameRule.action_path({{paths}}, ::Amber::DSL::ResourceNameRule::ResourceAction::Destroy)
        delete %action_path, {{controller}}, :destroy, {{constraints}}, nil, {{file}}, {{line}}
      {% else %}
        {% raise "Invalid route action '#{action}'" %}
      {% end %}
    end
  end

  # Extended Router that processes Schema annotations
  # This is identical to the regular Router but adds Schema annotation processing
  class SchemaRouter
    include ResourceNameRule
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
