require "./engine"
require "./scope"
require "./route_info"
require "./drawn_route"
require "./answer_options_from_routes"

module Amber
  module Router
    # This is the main application handler all routers should finally hit this handler.
    class Router
      # The response extensions a path can end in, dot included (`".json"`),
      # one per `Content::TYPE` key. No key is a dotted suffix of another, so
      # at most one of them ends any path.
      PATH_EXTENSIONS = Controller::Helpers::Responders::Content::TYPE.keys.map { |key| ".#{key}" }
      # The order `#allowed_methods_at` lists these methods in; a method
      # drawn outside the list follows them, in the order it was first drawn.
      LIST_OF_METHODS_IN_ALLOW_ORDER = %w[GET HEAD POST PUT PATCH DELETE OPTIONS TRACE CONNECT]
      property :routes, :routes_hash, :socket_routes, :scope

      def initialize
        @routes = RouteSet(Route).new
        @routes_hash = {} of String => Route
        @list_of_drawn_routes = [] of DrawnRoute
        @list_of_first_priorities = [] of UInt32
        @list_of_drawn_methods = [] of String
        @named_routes = {} of Symbol => Route
        @extension_routes_drawn = false
        @socket_routes = Array(NamedTuple(path: String, handler: WebSockets::Server::Handler)).new
        @socket_route_constraints = {} of WebSockets::Server::Handler => Constraint
        @scope = Scope.new
      end

      # Returns the handler of the first socket route whose path is
      # *request*'s and whose constraint, if it was declared in a
      # `constraint` block, *request* meets. Raises
      # `Exceptions::RouteNotFound` when there is none.
      def get_socket_handler(request) : WebSockets::Server::Handler
        socket_route = @socket_routes.find do |candidate_route|
          next false unless candidate_route[:path] == request.path

          constraint = @socket_route_constraints[candidate_route[:handler]]?
          constraint.nil? || constraint.matches?(request)
        end
        raise Exceptions::RouteNotFound.new(request) unless socket_route

        socket_route[:handler]
      end

      # This registers all the routes for the application
      def draw(valve : Symbol, &)
        with DSL::Router.new(self, valve, scope) yield
      end

      def draw(valve : Symbol, namespace : String, &)
        scope.push(namespace)
        begin
          with DSL::Router.new(self, valve, scope) yield
        ensure
          scope.pop
        end
      end

      # Adds *route* to the table. The routing DSL also passes where it drew
      # the route and whether a verb line drew it on its own (a HEAD or
      # OPTIONS companion); `RouteAudit` reports with them. Companion routes
      # do not overwrite primary route metadata in `@routes_hash` or
      # `@named_routes`.
      def add(route : Route, declared_in_file : String = "", declared_on_line : Int32 = 0, drawn_as_companion : Bool = false) : Nil
        build_node(route.verb, route.resource)
        first_priority = @routes.insert_count.to_u32
        resource = "#{route.scope}#{route.resource}"
        @routes.add_under_verb(normalize_http_verb(route.verb), resource, route, route.constraints)
        @list_of_first_priorities << first_priority
        @list_of_drawn_routes << DrawnRoute.new(route, declared_in_file, declared_on_line, drawn_as_companion)
        note_drawn_method(route.verb.upcase)
        @extension_routes_drawn ||= spells_extension?(resource)
        unless drawn_as_companion
          @routes_hash["#{route.controller.downcase}##{route.action.to_s.downcase}"] = route
          if route_name = route.name
            @named_routes[route_name] = route
          end
        end
      end

      def add_socket_route(route, handler : WebSockets::Server::Handler)
        @socket_routes.push({path: route, handler: handler})
      end

      def route_defined?(request)
        match_by_request(request).found?
      end

      # Holds the socket route served by *handler* to *constraint*, the
      # `constraint` block its `websocket` line sits in.
      def constrain_socket_route(handler : WebSockets::Server::Handler, constraint : Constraint) : Nil
        @socket_route_constraints[handler] = constraint
      end

      # Returns the constraint the socket route served by *handler* was
      # declared under, or `nil` when it was declared outside any.
      def socket_route_constraint(handler : WebSockets::Server::Handler) : Constraint?
        @socket_route_constraints[handler]?
      end

      def socket_route_defined?(request)
        @socket_routes.map(&.[:path]).includes?(request.path)
      end

      # Matches *request* by its method and path. A WebSocket handshake over
      # HTTP/2 (an extended CONNECT, RFC 8441) is matched as the GET an
      # HTTP/1.1 handshake is, so it reaches the same HTTP route and is held
      # to the same request constraint.
      #
      # HTTP method names are case-sensitive (RFC 9110, section 9.1), and a
      # route drawn with `delete` answers the method `DELETE`. A request
      # whose method has a lowercase letter, such as `delete`, is a different
      # method and matches no route.
      def match_by_request(request)
        if request.opens_websocket_over_http2?
          http_verb = "GET"
        else
          http_verb = request.method
          request.enforce_form_body_limit
        end
        return RoutedResult(Route).new(nil) unless names_a_routable_method?(http_verb)

        match(http_verb, request.path, request)
      end

      # A route's verb is drawn in lowercase and answers the same name in
      # uppercase ASCII letters. Any other character in a request's method
      # (a lowercase letter, or a letter outside ASCII that a case conversion
      # would turn into one) names a different method.
      # :nodoc:
      # collar: none, match_by_request checks the spelling before looking up a route.
      def names_a_routable_method?(request_method : String) : Bool
        return false if request_method.empty?
        # Runs on every request: the block form allocates no iterator.
        request_method.each_byte do |byte|
          return false unless 'A'.ord <= byte <= 'Z'.ord
        end
        true
      end

      def match_by_controller_action(controller, action)
        @routes_hash["#{controller}##{action}"]
      end

      # Looks up a named route by its symbol name.
      def match_by_name(name : Symbol) : Route?
        @named_routes[name]?
      end

      # Matches a request path to a route. Within one lookup, routes compete in
      # the order they were drawn. A path that ends in a known response
      # extension may take two lookups, and the first that qualifies wins, so a
      # later `get "/overview.md"` answers `/overview.md` ahead of an earlier
      # `get "/overview"`.
      #
      # A path ending in a known response extension (`.json`, `.md`, ...) is
      # matched in this order:
      #
      # 1. the full path, when the route it reaches spells the extension as
      #    the fixed end of its own path (`get "/overview.md"`,
      #    `get "/overview(.md)"`) and that route's request constraint, if
      #    any, accepts `request`. When the constraint rejects `request`, the
      #    routes drawn later on the same path (same verb, same path as
      #    written) are tried in drawn order, and the first whose constraint
      #    accepts `request`, or that has none, answers; header and media-type
      #    `api_version` blocks that draw `/export.json` rely on this;
      # 2. the path without the extension (`/users/1.json` matches
      #    `/users/:id`, and the controller responds in that format);
      # 3. the full path as written.
      #
      # Step 1 runs only when some drawn route spells a known extension, so an
      # app without one matches exactly as before. When no route on the path
      # takes `request` in step 1, the first of them is not offered again,
      # neither in step 3 nor in step 2 through another expansion of the same
      # route (`get "/notes(.md)"` also matches `/notes`). A different route
      # that matches the path without the extension still answers; when none
      # does, the path is not found.
      #
      # A path with an empty segment (`//admin`, `/admin//`) or a dot segment
      # (`/./admin`, `/admin/..`, percent-encoded or not) matches no route;
      # it is never matched as the path without that segment. One trailing
      # `/` (`/admin/`) still matches as before. Step 2 applies the same
      # rule to the path without its extension, and is skipped when the
      # extension is the whole last segment (`/admin/.json`).
      def match(http_verb : Symbol | String, resource : String, request : HTTP::Request? = nil) : RoutedResult(Route)
        return RoutedResult(Route).new(nil) if has_an_empty_or_dot_segment?(resource)

        resource = RoutePath.for_match(resource) || return RoutedResult(Route).new(nil)
        extension = content_ext(resource)
        return find_route(http_verb, resource) unless extension

        stripped_resource = resource.byte_slice(0, resource.bytesize - extension.bytesize)
        return find_route(http_verb, resource) unless strippable_to?(stripped_resource)

        rejected_route : Route? = nil
        if @extension_routes_drawn
          literal = find_route(http_verb, resource)
          if declares_extension?(literal, extension)
            return literal if constraint_accepts?(literal, request)
            if later_match = later_route_taking_request(literal, request)
              return later_match
            end
            rejected_route = literal.payload?
          end
        end

        stripped = find_route(http_verb, stripped_resource)
        return fallback_after_rejection(stripped, rejected_route) if rejected_route
        return stripped if stripped.found?

        literal || find_route(http_verb, resource)
      end

      # A rejected extension must never select the same route again.
      private def fallback_after_rejection(stripped : RoutedResult(Route), rejected : Route) : RoutedResult(Route)
        return stripped if stripped.found? && !same_registration?(stripped.payload?, rejected)
        RoutedResult(Route).new(nil)
      end

      # Returns whether this server recognizes *method* on any resource.
      # collar: none, Pipeline#call checks built-in and drawn methods before sending 405.
      def recognizes_method?(method : String) : Bool
        LIST_OF_METHODS_IN_ALLOW_ORDER.includes?(method) || @list_of_drawn_methods.includes?(method)
      end

      # The methods a request to *path* can use: each method some route on
      # *path* was drawn for, in `LIST_OF_METHODS_IN_ALLOW_ORDER`, as an
      # `Allow` header lists them (RFC 9110, section 10.2.1).
      # The HEAD and OPTIONS routes a verb line draws beside its own count.
      #
      # Given *request*, a method counts only when one of its routes on
      # *path* would take that request: a route drawn in a `constraint`
      # block (host, subdomain, header, `api_version`) whose constraint
      # rejects *request* is left out, as the pipeline would answer it 404.
      # Asking records nothing on *request*. Without *request*, every drawn
      # route counts.
      #
      # Returns an empty array when no route is drawn for *path*.
      def allowed_methods_at(path : String, request : HTTP::Request? = nil) : Array(String)
        @list_of_drawn_methods.select { |drawn_method| method_takes_request_at?(drawn_method, path, request) }
      end

      # Every route added to this router, in the order it was drawn, companions
      # included. Unlike `#all_routes`, two routes with the same controller and
      # action both appear, which is what `RouteAudit` needs to find duplicates.
      # Returns a copy; drawing a route is the only way to add one.
      def list_of_drawn_routes : Array(DrawnRoute)
        @list_of_drawn_routes.dup
      end

      # Returns the index in `#list_of_drawn_routes` of the route that added
      # the tree path with *priority* (a `TerminalSegment#priority`). One
      # drawn route adds several paths when it has optional `( )` parts.
      def drawn_order_of(priority : Int32) : Int32
        if index = @list_of_first_priorities.bsearch_index { |first_priority| first_priority > priority }
          index - 1
        else
          @list_of_first_priorities.size - 1
        end
      end

      # Returns all registered routes as RouteInfo structs for introspection.
      def all_routes : Array(RouteInfo)
        collected = [] of RouteInfo
        seen = Set(String).new

        @routes_hash.each do |_key, route|
          path = "#{route.scope}#{route.resource}"
          unique_key = "#{route.verb}:#{path}:#{route.action}"
          next if seen.includes?(unique_key)
          seen.add(unique_key)

          collected << RouteInfo.new(
            verb: route.verb,
            path: path,
            controller: route.controller,
            action: route.action.to_s,
            valve: route.valve.to_s,
            scope: route.scope.to_s,
            name: route.name.try(&.to_s),
            constraints: route.constraints.transform_values(&.to_s)
          )
        end

        collected.sort_by(&.path)
      end

      # Returns a formatted route table string suitable for display.
      def route_table : String
        route_table_for(all_routes)
      end

      # Returns a formatted route table string for a given list of routes.
      def route_table_for(routes : Array(RouteInfo)) : String
        String.build do |io|
          io << "Verb".ljust(8)
          io << "Path".ljust(40)
          io << "Controller#Action".ljust(40)
          io << "Pipe".ljust(10)
          io << "Name".ljust(20)
          io << "\n"
          io << "-" * 118
          io << "\n"
          routes.each do |route|
            io << route.to_s
            io << "\n"
          end
        end
      end

      # Whether *stripped_path*, a path with its extension cut off, may be
      # matched in place of the path as sent: it neither ends in `/` (the
      # extension was the whole last segment) nor has an empty or dot segment.
      private def strippable_to?(stripped_path : String) : Bool
        !stripped_path.ends_with?('/') && !has_an_empty_or_dot_segment?(stripped_path)
      end

      # Whether *path* has an empty segment before its last byte (`//`), or a
      # segment that is `.` or `..`, each dot written as `.` or as `%2E`
      # (the dot segments of RFC 3986, section 3.3, and of the WHATWG URL
      # Standard's path parser). Scans bytes in place and allocates nothing.
      private def has_an_empty_or_dot_segment?(path : String) : Bool
        bytes = path.to_slice
        segment_start = 0
        index = 0
        while index <= bytes.size
          if index == bytes.size || bytes[index] == '/'.ord
            segment = bytes[segment_start, index - segment_start]
            return true if dot_segment?(segment)
            return true if segment.empty? && segment_start > 0 && index < bytes.size
            segment_start = index + 1
          end
          index += 1
        end
        false
      end

      # Whether *segment* is `.` or `..`, each dot written as `.`, `%2E` or `%2e`.
      private def dot_segment?(segment : Bytes) : Bool
        dots = 0
        index = 0
        while index < segment.size
          if segment[index] == '.'.ord
            index += 1
          elsif segment[index] == '%'.ord && index + 2 < segment.size &&
                segment[index + 1] == '2'.ord && (segment[index + 2] | 0x20) == 'e'.ord
            index += 3
          else
            return false
          end
          dots += 1
          return false if dots > 2
        end
        dots > 0
      end

      private def build_node(http_verb : Symbol | String, resource : String)
        "#{http_verb.to_s.downcase}#{resource}"
      end

      private def find_route(http_verb : Symbol | String, resource : String) : RoutedResult(Route)
        {% if flag?(:amber_router_legacy_match) %}
          @routes.find(build_node(http_verb, resource))
        {% elsif flag?(:amber_router_best_match) %}
          @routes.find_best(normalize_http_verb(http_verb), resource)
        {% else %}
          @routes.find_span(normalize_http_verb(http_verb), resource)
        {% end %}
      end

      private def normalize_http_verb(http_verb : Symbol) : String
        case http_verb
        when :GET, :get       then "get"
        when :POST, :post     then "post"
        when :PUT, :put       then "put"
        when :PATCH, :patch   then "patch"
        when :DELETE, :delete then "delete"
        when :HEAD, :head     then "head"
        when :OPTIONS, :options
          "options"
        else
          http_verb.to_s.downcase
        end
      end

      private def normalize_http_verb(http_verb : String) : String
        case http_verb
        when "GET", "get"         then "get"
        when "POST", "post"       then "post"
        when "PUT", "put"         then "put"
        when "PATCH", "patch"     then "patch"
        when "DELETE", "delete"   then "delete"
        when "HEAD", "head"       then "head"
        when "OPTIONS", "options" then "options"
        else                           http_verb.downcase
        end
      end

      # Returns the known response extension at the end of `path`, dot
      # included (`".md"`), or `nil`.
      private def content_ext(path : String) : String?
        return unless path.includes?('.')
        PATH_EXTENSIONS.find { |extension| path.ends_with?(extension) }
      end

      # True when the matched pattern (verb, scope and resource, with optional
      # parts already expanded) ends in a fixed segment that spells
      # `extension`. A variable segment such as `:slug.md` spells nothing.
      private def declares_extension?(result : RoutedResult(Route), extension : String) : Bool
        return false unless result.found?
        last_segment = result.path.rpartition('/').last
        return false if last_segment.starts_with?(':') || last_segment.starts_with?('*')
        last_segment.ends_with?(extension)
      end

      # Whether two matches came from one drawn route: the same verb, scope and
      # resource as written, and the same controller action. The optional
      # expansions of one route share all of these.
      private def same_registration?(candidate : Route?, drawn : Route) : Bool
        return false unless candidate
        candidate.trail == drawn.trail &&
          candidate.controller == drawn.controller &&
          candidate.action == drawn.action
      end

      # The first route drawn after *rejected*'s route on the same tree path
      # whose request constraint accepts *request*, or that has none, or `nil`
      # when there is none. Each later route is asked once, and an acceptance
      # is recorded as `#constraint_accepts?` records it.
      private def later_route_taking_request(rejected : RoutedResult(Route), request : HTTP::Request?) : RoutedResult(Route)?
        return unless request
        return unless @routes.has_a_later_route_at_same_path?(rejected)

        @routes.each_later_result_at_same_path(rejected) do |later_match|
          return later_match if constraint_accepts?(later_match, request)
        end
        nil
      end

      # A constraint that reads `request.params` sees the candidate's route
      # parameters, because the candidate stands as the request's matched route
      # while the constraint runs. An accepted check is recorded on the request
      # against this exact result, so the pipeline skips its own check only when
      # this result became the request's matched route.
      private def constraint_accepts?(result : RoutedResult(Route), request : HTTP::Request?) : Bool
        constraint = result.payload?.try(&.request_constraint)
        return true unless constraint && request
        accepted = request.matching_candidate(result) { constraint.matches?(request) }
        request.request_constraint_accepted!(result) if accepted
        accepted
      end

      # Whether a route drawn for *drawn_method* on *path* would take
      # *request*. The lookup is the one a request with that method makes
      # (`#match` with the request, so a path ending in a response extension
      # falls back as it does there); then the route it finds, or one drawn
      # after it on the same path, has no request constraint or one that
      # accepts *request*.
      private def method_takes_request_at?(drawn_method : String, path : String, request : HTTP::Request?) : Bool
        return match(drawn_method, path).found? unless request

        # While serving an OPTIONS companion, the selected registration
        # already established that this method is allowed on this exact path.
        if drawn_method == "OPTIONS" && request.method == drawn_method && path == request.path
          return true if request.request_constraint_accepted?(request.matched_route)
        end

        request.keeping_constraint_check do
          route_takes_request?(match(drawn_method, path, request), request)
        end
      end

      # Whether *result*'s route, or a route drawn after it on the same path,
      # would take *request*, as `HTTP::Request#matched_route` decides.
      private def route_takes_request?(result : RoutedResult(Route), request : HTTP::Request) : Bool
        return false unless result.found?
        return true if constraint_would_accept?(result, request)
        return false unless @routes.has_a_later_route_at_same_path?(result)

        @routes.each_later_result_at_same_path(result) do |later_result|
          return true if constraint_would_accept?(later_result, request)
        end
        false
      end

      # Asks the request constraint of *result*'s route about *request*
      # without recording the answer on *request*, which already holds the
      # check for the route that is answering it.
      private def constraint_would_accept?(result : RoutedResult(Route), request : HTTP::Request) : Bool
        return true if request.request_constraint_accepted?(result)
        return false if request.request_constraint_rejected?(result)
        constraint = result.payload?.try(&.request_constraint)
        return true unless constraint
        request.matching_candidate(result) { constraint.matches?(request) }
      end

      # Adds *drawn_method* to the methods `#allowed_methods_at` asks about,
      # keeping them in `LIST_OF_METHODS_IN_ALLOW_ORDER`.
      private def note_drawn_method(drawn_method : String) : Nil
        return if @list_of_drawn_methods.includes?(drawn_method)

        list_of_known_methods = LIST_OF_METHODS_IN_ALLOW_ORDER.select { |known_method| known_method == drawn_method || @list_of_drawn_methods.includes?(known_method) }
        list_of_other_methods = @list_of_drawn_methods.reject { |other_method| LIST_OF_METHODS_IN_ALLOW_ORDER.includes?(other_method) }
        list_of_other_methods << drawn_method unless LIST_OF_METHODS_IN_ALLOW_ORDER.includes?(drawn_method)
        @list_of_drawn_methods = list_of_known_methods + list_of_other_methods
      end

      # A conservative test made once per drawn route: whether any fixed
      # segment of its path, optional parentheses removed, ends in a known
      # extension. It is true for every route that can spell an extension at
      # its end, and for some that cannot (`/notes.md/:id`), which only costs
      # those apps the extra full-path lookup.
      private def spells_extension?(trail : String) : Bool
        stripped = trail.delete("()")
        normalized = RoutePath.for_match(stripped) || stripped
        normalized.split('/').any? do |segment|
          next false if segment.starts_with?(':') || segment.starts_with?('*')
          PATH_EXTENSIONS.any? { |extension| segment.ends_with?(extension) }
        end
      end
    end
  end
end
