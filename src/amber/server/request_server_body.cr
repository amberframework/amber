{% unless flag?(:without_zlib) %}
  require "compress/deflate"
  require "compress/gzip"
  require "compress/zlib"
{% end %}
require "http/request"

# Reopens `HTTP::Request` with the body the HTTP server built for a request,
# so Amber can put it back on every exit path. This lives in its own file,
# required by the router, the pipeline and the server's
# deadline processor (`Amber::Server::ApplyConnectionDeadlines`), because the
# TLS and HTTP/2 server fixtures load the deadline processor without the
# router. Mirrors `../http2/request_line_method`.
class HTTP::Request
  @original_server_body : IO?
  @original_server_body_recorded = false

  # :nodoc:
  # Records the body the HTTP server built for this request, once, before
  # anything (the connection-deadline wrapper, routing's form-size guard, a
  # body parse, or a pipe) replaces it. Called at the outermost Amber entry
  # of each request, so the body it remembers is always the one the server's
  # own request loop created.
  def record_server_body : Nil
    return if @original_server_body_recorded
    @original_server_body_recorded = true
    @original_server_body = body
  end

  # :nodoc:
  # Restores the body `record_server_body` remembered, whatever replaced it
  # while the request was handled. Amber swaps `request.body` for a deadline
  # wrapper, a size-bounded reader, or a re-readable copy; the HTTP server of
  # Crystal before 1.21.1 looks at `request.body` after the handler to decide
  # whether the keep-alive connection may serve another request, and knows
  # only its own body types. Putting the server's own body back lets it drain
  # or close an unread body instead of parsing the leftover bytes as the next
  # request (a request smuggling / desync). Idempotent, and called on every
  # exit path. Crystal 1.21.1 and later, and Amber's own request loop on
  # Crystal 1.22 and later, keep their own handle on the original body, so
  # this changes nothing for them.
  def restore_server_body : Nil
    return unless @original_server_body_recorded
    self.body = @original_server_body
  end

  # :nodoc:
  # Whether the body the HTTP server built for this request is a decompressing
  # reader. Crystal before 1.21.1 inflates a `gzip` or `deflate` request body
  # into one (GHSA-jfq5-c3x6-w7jj), and the standard library's keep-alive loop
  # drains only `FixedLengthContent` and `ChunkedContent`, so such a body left
  # unread keeps the connection open. Read on the recorded server body, the
  # reader as the server built it, before any Amber wrapper, so no unwrapping
  # is needed. Always `false` with `-Dwithout_zlib`, whose server never
  # decompresses, and `false` on Crystal 1.21.1 and later and on crystal-alpha,
  # which leave the raw body in place, and for an HTTP/2 request, whose body is
  # the raw stream.
  def server_body_inflated? : Bool
    {% if flag?(:without_zlib) %}
      false
    {% else %}
      recorded = @original_server_body
      recorded.is_a?(Compress::Gzip::Reader) ||
        recorded.is_a?(Compress::Deflate::Reader) ||
        recorded.is_a?(Compress::Zlib::Reader)
    {% end %}
  end
end
