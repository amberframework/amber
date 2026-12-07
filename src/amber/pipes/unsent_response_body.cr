module Amber
  module Pipe
    # Empties a response whose status line and headers are still unsent, so
    # the error page that replaces it is the whole body.
    #
    # A handler that writes part of a body and then raises leaves those bytes
    # in the response's output: in the response's own buffer, or held back by
    # `Compression::CompressedOutput` until it has seen 1,024 bytes. Without
    # this, the error page was written after them and the client received the
    # abandoned bytes ahead of the page.
    #
    # :nodoc:
    module UnsentResponseBody
      # Headers that describe the abandoned body, which the error page does
      # not inherit. Every other header stays (security headers, CORS headers,
      # `Vary`, cookies), as before.
      LIST_OF_ABANDONED_BODY_HEADERS = {
        "Content-Encoding", "Content-Length", "Content-Range", "Content-Disposition",
        "Content-MD5", "ETag", "Last-Modified", "Accept-Ranges", "Transfer-Encoding",
      }

      # Discards everything written to the response of *context* so far and
      # the headers that described it, and keeps the rest of the headers and
      # the cookies. An output a pipe wrapped the response in (the compression
      # pipe's) is dropped with what it held, so the page that follows is sent
      # without a content coding. The caller has checked that the status line
      # and headers are unsent.
      def self.discard(context : HTTP::Server::Context) : Nil
        response = context.response
        kept_headers = HTTP::Headers.new
        response.headers.each do |name, list_of_values|
          next if LIST_OF_ABANDONED_BODY_HEADERS.any? { |abandoned| abandoned.compare(name, case_insensitive: true) == 0 }
          kept_headers[name] = list_of_values
        end
        list_of_cookies = response.cookies.to_a

        response.reset

        kept_headers.each { |name, list_of_values| response.headers[name] = list_of_values }
        list_of_cookies.each { |cookie| response.cookies << cookie }
      end
    end
  end
end
