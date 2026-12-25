module Amber
  module Pipe
    # The Error pipe catches RouteNotFound and returns a 404. It responds based
    # on the `Accepts` header as JSON or HTML. It also catches any runtime
    # Exceptions and answers 500: in development with the exception and its
    # backtrace, elsewhere with a fixed text and a request id. The log holds
    # the exception with the same id.
    class Error < Base
      Log = ::Log.for("error")

      # Renders the error page for an exception raised further down the
      # pipeline. An exception raised after the response's status line and
      # headers went to the client is raised again instead: the page can no
      # longer replace them, and the HTTP server logs it and closes the
      # connection.
      #
      # `HTTP::Server::ClientError` is raised again too: the client is gone
      # (its connection failed, or a connection deadline ended a body read),
      # no page or 400 can reach it, and the server's request loop ends it
      # quietly. This is the one rule for that error on a request's path; the
      # schema body parsers (CBOR, COSE, registered parsers and the
      # standalone fallback) follow it and point here.
      def call(context : HTTP::Server::Context)
        raise Amber::Exceptions::RouteNotFound.new(context.request) unless context.valid_route?
        call_next(context)
      rescue ex : HTTP::Server::ClientError
        raise ex
      rescue ex : Exception
        raise ex if context.response.headers_sent?

        # The page is the whole body: what the failed handler wrote is dropped.
        UnsentResponseBody.discard(context)
        render_error_page(context, ex)
      end

      # Also called by `Amber::Pipe::Pipeline` for a failure before any pipe ran.
      protected def render_error_page(context : HTTP::Server::Context, exception : Exception) : Nil
        error = Amber::Controller::Error.new(context, exception)
        status_code = status_code_for(exception)
        return render_server_fault(context, exception, error, status_code) if Support::ServerFault.status?(status_code)

        if exception.is_a?(Amber::Exceptions::Forbidden)
          context.response.status_code = 403
          context.response.print(error.forbidden)
          Log.warn(exception: Support::LoggedException.for(exception)) { paint(error_msg(context, 403), :yellow) }
        elsif exception.is_a?(Amber::Exceptions::BadRequest) || exception.is_a?(Amber::Exceptions::Controller::MalformedReferer)
          context.response.status_code = exception.status_code
          context.response.print(error.bad_request)
          Log.warn { paint(error_msg(context, exception.status_code), :yellow) }
        elsif exception.is_a?(Amber::Schema::RequestParseError)
          # A request body that could not be decoded, such as one beyond a
          # limit, read by an action through the schema parsers directly.
          context.response.status_code = exception.http_status
          context.response.print(error.bad_request)
          Log.warn { paint(error_msg(context, exception.http_status), :yellow) }
        elsif exception.is_a?(Amber::Exceptions::RouteNotFound)
          context.response.status_code = 404
          context.response.print(error.not_found)
          Log.warn(exception: Support::LoggedException.for(exception)) { paint(error_msg(context, 404), :yellow) }
        end
      end

      # The status that answers *exception*: its own for a request Amber
      # refuses, and 500 for everything else.
      private def status_code_for(exception : Exception) : Int32
        case exception
        when Amber::Exceptions::Forbidden                    then 403
        when Amber::Exceptions::BadRequest                   then exception.status_code
        when Amber::Schema::RequestParseError                then exception.http_status
        when Amber::Exceptions::Controller::MalformedReferer then exception.status_code
        when Amber::Exceptions::RouteNotFound                then 404
        else                                                      500
        end
      end

      # Logs *exception* with the page's request id, then sends the page. The
      # log comes first, so the exception is on record when an application's
      # own error page raises too.
      private def render_server_fault(context : HTTP::Server::Context, exception : Exception, error : Amber::Controller::Error, status_code : Int32) : Nil
        Log.error(exception: Support::LoggedException.for(exception)) { paint("#{error_msg(context, status_code)} - Request ID: #{error.request_id}", :red) }
        context.response.status_code = status_code
        context.response.print(error.internal_server_error)
      end

      private def paint(message : String, color : Symbol)
        Support::LogColor.paint(message, color, Amber.settings.logging.colorize)
      end

      # The method can come from the `_method` field and the path from the
      # client, so their control characters are written as escapes.
      private def error_msg(context : HTTP::Server::Context, number : Int) : String
        request = context.request
        Logger.escape_control_characters("Error #{number} - #{request.method} #{request.path}")
      end
    end
  end
end
