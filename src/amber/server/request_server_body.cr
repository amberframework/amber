{% unless flag?(:without_zlib) %}
  require "compress/deflate"
  require "compress/gzip"
  require "compress/zlib"
{% end %}
require "http/request"
require "./chunked_content_trailer"
require "./request_transfer_coding_state"
require "./field_value_leading_whitespace"
require "./chunked_content_keeps_read_failure"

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

  # :nodoc:
  # The status to refuse this HTTP/1 request with when Crystal before 1.22
  # parsed it where Crystal 1.22 refuses it: a request line with bytes 1.22
  # does not allow, or framing that may have left the body on the
  # connection, where it would be read as the next request. `nil` for every
  # other request. The caller answers with it and closes the connection.
  # Read after `record_server_body`.
  #
  # Crystal 1.22 refuses the framing cases in its own parser. Before that:
  #
  # * A body is built only for a `Transfer-Encoding` of exactly `chunked` (from 1.22 Amber lowercases it in any case first: decision 0044),
  #   so an unread body gets 400 for faulty framing or 501 for a final
  #   chunked coding that this parser cannot decode (RFC 9112 §§6.1, 6.3).
  # * A header name that is not a token is kept as it came, so
  #   `Content-Length : 5` declares no body: 400 (RFC 9112, section 5.1).
  # * An HTTP/1.0 request with any `Transfer-Encoding` has faulty framing
  #   (RFC 9112, section 6.1): 400, whatever its coding, as Amber's request
  #   loop answers from Crystal 1.22 (decision 0054).
  #
  # Crystal 1.22 also refuses a request line whose method is not a token or
  # whose target holds a byte outside 0x21 to 0x7E (`HTTP.validate_token` and
  # `HTTP.validate_resource`). Before that the parser splits the line on SP
  # alone, so `GET /\v HTTP/1.1` or `GE\vT / HTTP/1.1` reaches the app with
  # the control byte in it: 400 (RFC 9112, sections 3, 3.1 and 3.2). A
  # percent-encoded byte such as `%0B` is visible and stays accepted. The
  # target is read as it came on the line, before a URI parse can rewrite it.
  # An HTTP/2 request with such bytes never gets here: its stream is reset
  # first (`.check_request_line_bytes`).
  def misread_framing_refusal : HTTP::Status?
    {% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
      return unless version.starts_with?("HTTP/1.")
      return HTTP::Status::BAD_REQUEST unless HTTP::Request.http_token?(@method) && HTTP::Request.visible_target?(@resource)
      return HTTP::Status::BAD_REQUEST unless headers.all? { |name, _| HTTP::Request.http_token?(name) }
      return HTTP::Status::BAD_REQUEST if version == "HTTP/1.0" && headers.has_key?("Transfer-Encoding")
      # Joining lines hides empty fields and can close a quote on another line.
      if @original_server_body.nil? && (list_of_values = headers.get?("Transfer-Encoding"))
        coding = Amber::Server::RequestTransferCodingState::Absent
        list_of_values.each { |value| coding = coding.after_field(value) }
        return coding.chunked? ? HTTP::Status::NOT_IMPLEMENTED : HTTP::Status::BAD_REQUEST
      end
    {% end %}
    nil
  end

  # :nodoc:
  # Raises `ArgumentError` for a method that is not a token or a target with
  # a byte outside 0x21 to 0x7E, with the messages `HTTP::Request.new` raises
  # on Crystal 1.22 and later. `Amber::HTTP2::Stream` calls it before it
  # builds a request, so on Crystal 1.20 and 1.21 such an HTTP/2 stream is
  # reset with PROTOCOL_ERROR, as on 1.22. Does nothing on Crystal 1.22 and
  # later, where `HTTP::Request.new` makes the same check.
  def self.check_request_line_bytes(method : String, resource : String) : Nil
    {% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
      raise ArgumentError.new("Invalid HTTP method") unless http_token?(method)
      raise ArgumentError.new("Invalid HTTP resource: #{resource.inspect}") unless visible_target?(resource)
    {% end %}
  end

  {% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
    # :nodoc:
    # A method or field name: one or more `tchar` (RFC 9110, section 5.6.2).
    def self.http_token?(text : String) : Bool
      return false if text.empty?

      text.to_slice.all? do |byte|
        character = byte.unsafe_chr
        character.ascii_alphanumeric? || character.in?('!', '#', '$', '%', '&', '\'', '*', '+', '-', '.', '^', '_', '`', '|', '~')
      end
    end

    # :nodoc:
    # A request target of visible US-ASCII bytes only, as Crystal 1.22's
    # `HTTP.validate_resource` requires: no control byte, SP, DEL or byte
    # above 0x7E (RFC 9112, section 3.2).
    def self.visible_target?(target : String) : Bool
      !target.empty? && target.to_slice.all?(0x21_u8..0x7E_u8)
    end
  {% end %}
end
