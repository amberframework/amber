require "./base"
require "../exceptions/page"

module Amber::Controller
  class Error < Base
    def initialize(@context : HTTP::Server::Context, @ex : Exception)
      super(@context)
      Amber::Support::AcceptHeader.vary_by_accept(@context.response.headers)
      @context.response.content_type = content_type
    end

    module Helpers
      def bad_request
        response_format
      end

      def forbidden
        response_format
      end

      def not_found
        response_format
      end

      # Answers a fault of the server. Outside development the page holds a
      # fixed text and `#request_id`; the exception's message is in the log.
      def internal_server_error
        server_fault_format
      end

      # The id that `Amber::Pipe::Error` writes next to the exception in the
      # log. An application's own error page can show it, so that a visitor's
      # report leads to the log line.
      getter request_id : String { Amber::Support::ServerFault.new_request_id }

      # The response's media type: JSON or HTML, whichever of the two the
      # request's `Accept` header weights highest above 0 (parameters and
      # letter case aside; the earlier range on a tie), and plain text when
      # it names neither. It is chosen from these three, so the client's
      # header is never echoed back.
      # collar: none, private; reached through the error page (error_spec.cr "the error page's media type from Accept weights" contexts)
      private def content_type
        accept = context.request.headers["Accept"]? || return "text/plain"
        preferred = Amber::Support::AcceptHeader.preferred(accept) do |media_type|
          media_type if media_type == "application/json" || media_type == "text/html"
        end
        preferred || "text/plain"
      end

      private def response_format
        return server_fault_format if Amber::Support::ServerFault.status?(context.response.status_code)

        exception_format
      end

      private def exception_format
        case content_type
        when "application/json"
          {"error": @ex.message}.to_json
        when "text/html"
          html_response
        else
          @ex.message
        end
      end

      # The page for a 5xx. Every page method reaches it, so an application's
      # `internal_server_error` that calls `response_format` is covered too.
      private def server_fault_format
        return exception_format if Amber::Support::ServerFault.shows_details?

        message = Amber::Support::ServerFault::PUBLIC_MESSAGE
        case content_type
        when "application/json"
          {"error": message, "request_id": request_id}.to_json
        when "text/html"
          "<html><body><pre>#{message}\nRequest ID: #{HTML.escape(request_id)}</pre></body></html>"
        else
          "#{message}\nRequest ID: #{request_id}"
        end
      end

      private def html_response
        if Amber.env.development?
          Amber::Exceptions::Page.new(context, @ex)
        else
          "<html><body><pre>#{HTML.escape(@ex.message.to_s)}</pre></body></html>"
        end
      end
    end

    include Amber::Controller::Error::Helpers
  end
end
