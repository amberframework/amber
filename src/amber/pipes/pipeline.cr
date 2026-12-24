{% unless flag?(:without_zlib) %}
  require "compress/deflate"
  require "compress/gzip"
  require "compress/zlib"
{% end %}
require "../server/request_server_body"

module Amber
  module Pipe
    # This class picks the correct pipeline based on the request
    # and executes it.
    class Pipeline < Base
      getter pipeline
      getter valve : Symbol

      def initialize(@valve = :web)
        @pipeline = {} of Symbol => Array(HTTP::Handler)
        @pipeline[@valve] = [] of HTTP::Handler
        @drain = {} of Symbol => (HTTP::Handler | (HTTP::Server::Context ->))
      end

      # Dispatches a request and releases its resources on every exit.
      def call(context : HTTP::Server::Context) : Nil
        websocket = context.websocket?
        track_pending_request = !websocket
        Amber::Jobs::Worker.begin_request if track_pending_request

        # Remember the server's own request body before routing or a pipe can
        # replace it, so `restore_server_body` can put it back on every exit
        # path (with deadlines off, this handler is the outermost Amber entry).
        context.request.record_server_body

        # With connection deadlines on, the server has already refused it.
        if status = context.request.misread_framing_refusal
          respond_to_misread_framing(context, status)
          return
        end

        # Checked before routing, because routing can read the body to resolve
        # `_method`, and before every pipe.
        if refuses_content_encoding?(context.request)
          respond_to_content_encoded_request(context)
          return
        end

        # The application accepts encoded bodies. On Crystal before 1.21.1 the
        # server inflated a gzip or deflate body into a reader its keep-alive
        # loop does not drain, so an action, 404 or halt that leaves it unread
        # would keep the connection and let leftover bytes be read as the next
        # request. Close the connection: set before the handler so it goes out
        # with the response headers, and again in `ensure`, because an answer
        # that resets the response (`respond_with_status`) drops it.
        if context.request.server_body_inflated?
          context.response.headers["Connection"] = "close"
        end

        has_reached_a_pipe = false
        dispatch_route(context, websocket) { has_reached_a_pipe = true }
      rescue e : Amber::Exceptions::BadRequest
        # Answer directly: routing raises a rejected form body again, so the
        # Error pipe would hit the same error while re-resolving the route.
        respond_without_pipes(context, e, e.status_code)
      rescue e : Amber::Schema::RequestParseError
        respond_without_pipes(context, e, e.http_status)
      rescue e : Amber::Exceptions::Base
        # Once the status line and headers have gone out, no error page can
        # replace them; the HTTP server logs the error and closes the connection.
        raise e if context.response.headers_sent?

        # A request rejected here (no route, a failed route constraint, or a
        # socket-only path without an upgrade) never reached a pipeline's
        # pipes, so its error page gets its security headers here.
        write_security_headers_outside_pipeline(context)
        render_error_page(context, e)
      rescue e : HTTP::Server::ClientError
        raise e
      rescue e : Exception
        # Routing can read the body for `_method` and calls the application's
        # constraints. A fault of the server there meets no Error pipe, so it
        # is answered here. One from a pipe or an action is the Error pipe's.
        raise e if has_reached_a_pipe
        respond_without_pipes(context, e, 500)
      ensure
        # This handler is the outermost HTTP::Handler (Amber::Server passes it
        # straight to HTTP::Server.new), so it sees every request finish,
        # success or error. Upload tempfiles and the multipart body copy are
        # deleted here, unless the action kept an upload with
        # `Amber::Router::File#move_to` or `#retain!`.
        context.request.delete_uploaded_files
        context.request.restore_server_body
        # The server's loop reads this header after the handler, even when the
        # response headers have already gone out.
        if context.request.server_body_inflated? && context.response.upgrade_handler.nil?
          context.response.headers["Connection"] = "close"
        end
        Amber::Jobs::Worker.end_request if track_pending_request
      end

      # Select the route once so checking a fallback never repeats a constraint.
      # Yields once the route is settled, before the socket or a pipe runs.
      private def dispatch_route(context : HTTP::Server::Context, websocket : Bool, & : ->) : Nil
        unless context.valid_route?
          return if answer_disallowed_method(context)
          raise Amber::Exceptions::RouteNotFound.new(context.request)
        end

        http_route = context.request.matched_route.payload?

        if websocket
          # A socket declared in a `constraint` block is held to that block,
          # through the socket route lookup. A socket declared outside any is
          # held to the constraint of an HTTP route on the same path.
          socket_handler = context.request.process_websocket
          if Amber::Server.router.socket_route_constraint(socket_handler).nil?
            check_request_constraint!(context, http_route)
          end

          # The handshake goes straight to the socket handler, past every
          # pipeline's pipes, whether or not an HTTP route also matches its path.
          write_application_security_headers(context)
          yield
          context.process_websocket_request(socket_handler)
        elsif http_route.nil?
          # A socket can share its path with an HTTP resource.
          return if answer_disallowed_method(context)
          raise Amber::Exceptions::RouteNotFound.new(context.request)
        else
          check_request_constraint!(context, http_route)
          yield
          @drain[context.valve].call(context)
          context.finalize_response!
        end
      end

      # Returns `true` when *request* carries a compressed body, in either of the
      # two forms a Crystal compiler can hand to Amber:
      #
      # * The `Content-Encoding` header names a coding other than `identity`,
      #   such as `gzip` or `deflate`. Every header line and every comma-separated
      #   coding is read; empty entries and `identity` in any case are ignored.
      #   Crystal 1.21.1 and later, and crystal-alpha with the GHSA-jfq5-c3x6-w7jj
      #   backport, leave the header and the raw body in place.
      # * `HTTP::Server` already wrapped the body in a decompressing reader (see
      #   `.body_inflated_by_server?`). Crystal before 1.21.1 does this for `gzip`
      #   and `deflate` and deletes `Content-Encoding` and `Content-Length`, so the
      #   header check alone sees a plain request.
      #
      # ```
      # request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Encoding" => "gzip"})
      # Amber::Pipe::Pipeline.content_encoded?(request) # => true
      # ```
      def self.content_encoded?(request : HTTP::Request) : Bool
        body_inflated_by_server?(request) || names_a_content_coding?(request)
      end

      # Returns `true` when `HTTP::Server` replaced the body of *request* with a
      # decompressing reader, which Crystal before 1.21.1 does for `gzip` and
      # `deflate` bodies with no limit on the inflated size
      # (GHSA-jfq5-c3x6-w7jj). The reader inflates only as it is read, so a
      # request refused at this point has had nothing inflated. Always `false` in
      # a program built with `-Dwithout_zlib`, whose server never decompresses.
      def self.body_inflated_by_server?(request : HTTP::Request) : Bool
        {% if flag?(:without_zlib) %}
          false
        {% else %}
          body = request.body
          # Under connection deadlines the body is read through a wrapper;
          # the check looks at what it wraps.
          body = body.body if body.is_a?(Amber::Server::RequestBodyWithDeadline)
          # `Amber::Server::RequestLoop` wraps every body to retire it with
          # its request.
          body = body.wrapped_body if body.is_a?(Amber::Server::RetirableRequestBody)
          # crystal-alpha wraps a `deflate` body in `Compress::Deflate::Reader`;
          # `Compress::Zlib::Reader` is checked as well, for a compiler that
          # treats `deflate` as zlib-framed.
          body.is_a?(Compress::Gzip::Reader) ||
            body.is_a?(Compress::Deflate::Reader) ||
            body.is_a?(Compress::Zlib::Reader)
        {% end %}
      end

      private def self.names_a_content_coding?(request : HTTP::Request) : Bool
        list_of_values = request.headers.get?("Content-Encoding")
        return false unless list_of_values

        list_of_values.any? do |value|
          value.split(',').any? do |coding|
            coding_name = coding.strip(" \t").downcase
            !coding_name.empty? && coding_name != "identity"
          end
        end
      end

      # Compressed request bodies are refused unless the application turns on
      # `params.accepts_encoded_request_bodies`. The refusal comes before anything
      # reads the body, so a refused body is never inflated, whichever compiler
      # built the app. An application that turns the setting on must bound the
      # body itself: on Crystal before 1.21.1 it arrives as a reader that inflates
      # without limit. The setting is read only for an encoded request, so a plain
      # request never depends on it.
      private def refuses_content_encoding?(request : HTTP::Request) : Bool
        return false unless Pipeline.content_encoded?(request)

        !Amber.settings.params.accepts_encoded_request_bodies?
      end

      # Answers `415 Unsupported Media Type` without reading the body. RFC 9110
      # names this status for an unsupported content coding (Section 15.5.16)
      # and has the response list the codings it accepts (Section 12.5.3), here
      # only `identity`. The connection is closed, because an unread body would
      # otherwise be parsed as the next request.
      private def respond_to_content_encoded_request(context : HTTP::Server::Context) : Nil
        write_application_security_headers(context)
        response = context.response
        response.status = HTTP::Status::UNSUPPORTED_MEDIA_TYPE
        response.headers["Accept-Encoding"] = "identity"
        response.headers["Connection"] = "close"
        response.content_type = "text/plain"
        response.print("415 Unsupported Media Type\n")
      end

      # See `HTTP::Request#misread_framing_refusal`.
      private def respond_to_misread_framing(context : HTTP::Server::Context, status : HTTP::Status) : Nil
        write_application_security_headers(context)
        response = context.response
        response.status = status
        response.headers["Connection"] = "close"
        response.content_type = "text/plain"
        response.print("#{status.code} #{status.description}\n")
      end

      # RFC 9110 sections 9.1 and 15.5.6 distinguish a method the server
      # recognizes from a missing resource. Honor the same request constraints
      # as the OPTIONS companion when constructing Allow.
      private def answer_disallowed_method(context : HTTP::Server::Context) : Bool
        request = context.request
        router = Amber::Server.router
        method = request.method
        unless router.recognizes_method?(method)
          # The wire parser rejects malformed methods with 400. A POST
          # override can still contain a non-token and keeps its 404.
          return false unless Amber::Support::FieldList.token?(method.to_slice)
          write_application_security_headers(context)
          context.response.status_code = 501
          context.response.print "501 Not Implemented\n"
          return true
        end
        # A route for this verb can already have been rejected by its
        # constraint. Preserve its 404 and never evaluate it a second time.
        if request.negotiated_by_accept?
          Amber::Support::AcceptHeader.vary_by_accept(context.response.headers)
        end
        return false if router.match(request.method, request.path).found?
        allowed = router.allowed_methods_at(request.path, request)
        if request.negotiated_by_accept?
          Amber::Support::AcceptHeader.vary_by_accept(context.response.headers)
        end
        return false if allowed.empty?
        write_application_security_headers(context)
        context.response.status_code = 405
        context.response.headers["Allow"] = allowed.join(", ")
        context.response.print "405 Method Not Allowed\n"
        true
      end

      # A socket-only route has no HTTP route payload, so only an HTTP
      # route's request constraint is checked. A check the router already
      # made for the matched route is not repeated: an acceptance lets the
      # request through, a rejection answers 404.
      private def check_request_constraint!(context : HTTP::Server::Context, http_route : Amber::Route?) : Nil
        return unless http_route
        constraint = http_route.request_constraint
        return unless constraint
        request = context.request
        matched_route = request.matched_route
        return if request.request_constraint_accepted?(matched_route)
        raise Amber::Exceptions::RouteNotFound.new(request) if request.request_constraint_rejected?(matched_route)
        if constraint.matches?(request)
          request.request_constraint_accepted!(matched_route)
          return
        end

        raise Amber::Exceptions::RouteNotFound.new(request)
      ensure
        if context.request.negotiated_by_accept?
          Amber::Support::AcceptHeader.vary_by_accept(context.response.headers)
        end
      end

      # Routing failed before any pipeline was chosen, so the application-wide
      # security headers apply; the route is not looked up again here.
      private def respond_without_pipes(context : HTTP::Server::Context, error : Exception, status : Int32) : Nil
        raise error if context.response.headers_sent?

        UnsentResponseBody.discard(context)
        write_application_security_headers(context)
        return Error.new.render_error_page(context, error) if Amber::Support::ServerFault.status?(status)

        context.response.status_code = status
        context.response.print(Amber::Controller::Error.new(context, error).bad_request)
      end

      # Connects pipes to a pipeline to process requests
      def build(valve : Symbol, &)
        @valve = valve
        @pipeline[valve] = [] of HTTP::Handler unless pipeline.has_key? valve
        with DSL::Pipeline.new(self) yield
      end

      def plug(pipe : HTTP::Handler)
        @pipeline[valve] << pipe
      end

      def prepare_pipelines
        pipeline.keys.each do |valve|
          @drain[valve] ||= build_pipeline(pipeline[valve], Amber::Pipe::Controller.new)
        end
      end

      # Renders *exception* through `Amber::Pipe::Error`, so the error page
      # answers the exception that was raised: a failed route constraint gets
      # the same 404 page, with the headers already written, as a request
      # that matched no route.
      private def render_error_page(context : HTTP::Server::Context, exception : Amber::Exceptions::Base) : Nil
        error_pipe = Amber::Pipe::Error.new
        error_pipe.next = ->(_context : HTTP::Server::Context) : Nil { raise exception }
        error_pipe.call(context)
      end

      # Writes security headers for an error response that no pipeline's
      # pipes produce. A request whose route matched but whose constraint
      # failed gets the `SecurityHeaders` pipe plugged into that route's
      # pipeline, and nothing when that pipeline plugs none. A WebSocket
      # handshake and a request with no route belong to no pipeline: they
      # get the application-wide settings (see
      # `write_application_security_headers`).
      private def write_security_headers_outside_pipeline(context : HTTP::Server::Context) : Nil
        matched_route = context.request.matched_route.payload?
        if matched_route && !context.websocket?
          if security_headers = plugged_security_headers(matched_route.valve)
            security_headers.write_headers(context)
          end
        else
          write_application_security_headers(context)
        end
      end

      # Writes the application-wide `security_headers` settings when the
      # application plugs `SecurityHeaders` into any pipeline. A header
      # already on the response is kept.
      private def write_application_security_headers(context : HTTP::Server::Context) : Nil
        SecurityHeaders.new.write_headers(context) if plugs_security_headers?
      end

      # Returns the `SecurityHeaders` pipe plugged into the pipeline for
      # *valve*, or `nil` when that pipeline plugs none.
      private def plugged_security_headers(valve : Symbol) : SecurityHeaders?
        list_of_pipes = pipeline[valve]?
        return unless list_of_pipes

        list_of_pipes.each do |pipe|
          return pipe if pipe.is_a?(SecurityHeaders)
        end
        nil
      end

      # Returns `true` when any pipeline plugs a `SecurityHeaders` pipe.
      private def plugs_security_headers? : Bool
        pipeline.each_key.any? { |valve| !plugged_security_headers(valve).nil? }
      end

      def build_pipeline(pipes, last_pipe : HTTP::Handler | (HTTP::Server::Context ->))
        if pipes.empty?
          last_pipe
        else
          0.upto(pipes.size - 2) { |i| pipes[i].next = pipes[i + 1] }
          pipes.last.next = last_pipe if last_pipe
          pipes.first
        end
      end
    end
  end
end
