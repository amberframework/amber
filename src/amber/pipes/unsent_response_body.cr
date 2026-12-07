module Amber
  module Pipe
    # Empties a response whose status line and headers are still unsent, so
    # the error page that replaces it is the whole answer.
    #
    # A handler that writes part of a body and then raises leaves those bytes
    # in the response's output: in the response's own buffer, or held back by
    # `Compression::CompressedOutput` until it has seen 1,024 bytes. Without
    # this, the error page was written after them and the client received the
    # abandoned bytes ahead of the page.
    #
    # The page answers the exception, not the action, so it also takes none
    # of what the failed action said about its own response: how to cache it,
    # what it contained, or which cookies to set.
    #
    # :nodoc:
    module UnsentResponseBody
      # Headers the error page does not inherit: those that describe the
      # abandoned body, those that say how the abandoned response may be
      # cached, and the cookies set on the way to the failure. Every other
      # header stays (security headers, CORS headers, `Vary`).
      LIST_OF_ABANDONED_RESPONSE_HEADERS = {
        "Content-Encoding", "Content-Length", "Content-Range", "Content-Disposition",
        "Content-MD5", "Content-Digest", "Repr-Digest", "Digest", "Content-Location",
        "Content-Language", "ETag", "Last-Modified", "Accept-Ranges", "Transfer-Encoding",
        "Cache-Control", "Expires", "Pragma", "Age", "Surrogate-Control", "CDN-Cache-Control",
        "Set-Cookie",
      }

      # What the page that follows is sent with: no cache, shared or private,
      # may store an error page.
      CACHE_CONTROL_OF_AN_ERROR_PAGE = "no-store"

      # Discards everything written to the response of *context* so far, the
      # headers listed above and the response's cookies (those waiting in
      # `context.cookies` included), keeps the rest of
      # the headers, and marks the response `Cache-Control: no-store`. An
      # output a pipe wrapped the response in (the compression pipe's) is
      # abandoned with what it held, so the page that follows is sent without
      # a content coding. The caller has checked that the status line and
      # headers are unsent.
      def self.discard(context : HTTP::Server::Context) : Nil
        response = context.response
        kept_headers = HTTP::Headers.new
        response.headers.each do |name, list_of_values|
          next if abandoned_header?(name)
          kept_headers[name] = list_of_values
        end
        wrapped_output = response.output
        wrapped_output.abandon if wrapped_output.is_a?(Compression::CompressedOutput)

        response.reset
        context.loaded_cookies.try(&.discard_waiting)

        kept_headers.each { |name, list_of_values| response.headers[name] = list_of_values }
        response.headers["Cache-Control"] = CACHE_CONTROL_OF_AN_ERROR_PAGE
      end

      private def self.abandoned_header?(name : String) : Bool
        LIST_OF_ABANDONED_RESPONSE_HEADERS.any? { |abandoned| abandoned.compare(name, case_insensitive: true) == 0 }
      end
    end
  end
end
