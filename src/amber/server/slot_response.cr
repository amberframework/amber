require "./slot_output"

module Amber
  class Server
    {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
      # The response `RequestLoop` makes fresh for every HTTP/1.1 request, so
      # a handler (or a fiber it started) that keeps it holds only its own
      # request's headers and output (design S1). Its output is a
      # `SlotOutput`. At the end of its request `#retire` closes it for good:
      # its output and its own connection reference become `RetiredIO`, and
      # `#reset`, `#upgrade`, `#upgrade_handler=` and `#respond_with_status`
      # raise `IO::Error`, so no method of a kept response can reach the
      # connection (design S4a). `#upgrade` writes its headers as a counted
      # call on the output, so a `#retire` while it writes quarantines the
      # lease and `RequestLoop` ends the connection.
      #
      # A response made with `discards_its_body: true` (`RequestLoop` makes
      # one for each HEAD request) writes its status line and headers, with
      # the `Content-Length` a GET would report, and none of its body (see
      # `DiscardedResponseBody`).
      # :nodoc:
      class SlotResponse < HTTP::Server::Response
        # Where the response's output takes its buffer.
        getter source : RequestSlotSource

        # Records the request semantics before the handler chooses a status.
        def initialize(io : IO, @source : RequestSlotSource, version : String = "HTTP/1.1", *,
                       @discards_its_body : Bool = false, @conditional_get : Bool = false)
          check_stdlib_internals
          @io = io
          @version = version
          @headers = HTTP::Headers.new
          @status = HTTP::Status::OK
          @wrote_headers = false
          slot_output = SlotOutput.new(io, source)
          @output = slot_output
          @original_output = slot_output
          slot_output.response = self
        end

        # Whether the response sends only its status line and headers.
        def discards_its_body? : Bool
          @discards_its_body || status_forbids_body?
        end

        private def status_forbids_body? : Bool
          status.informational? || status.no_content? || status.not_modified?
        end

        # :nodoc:
        # Called by HTTP::Server::Response::Output, which cannot call a
        # protected override on a subclass. A streaming write can already
        # have selected chunked encoding here.
        def write_headers : Nil
          output = slot_output
          output.counted_call do
            return if headers_written?
            bodiless = status_forbids_body?
            if bodiless
              headers.delete("Transfer-Encoding")
              headers.delete("Content-Length") unless may_keep_explicit_length?
            end
            output.discard_body if bodiless || @discards_its_body
            super
          end
        end

        # RFC 9110 §8.6. Only the action knows the length of the corresponding
        # 200 representation. The discarded bytes cannot establish that length.
        private def may_keep_explicit_length? : Bool
          return false unless status.not_modified? && @conditional_get
          length = headers["Content-Length"]?
          return false unless length && !length.empty?
          length.each_byte do |byte|
            return false unless '0'.ord <= byte <= '9'.ord
          end
          true
        end

        # Whether the response's request has finished.
        def retired? : Bool
          @io.same?(RetiredIO::INSTANCE)
        end

        # The output the response was made with, whatever `#output` now
        # points to (the compression pipe wraps it).
        def slot_output : SlotOutput
          output = @original_output
          raise RequestSlotLease::StateError.new("A SlotResponse was made with another output") unless output.is_a?(SlotOutput)
          output
        end

        # Whether the status line and headers were written.
        def headers_written? : Bool
          wrote_headers?
        end

        # Retires the output (see `SlotOutput#retire`) and then the response.
        # Returns `true` when the output's lease had no write in flight.
        def retire : Bool
          released_cleanly = slot_output.retire
          @io = RetiredIO::INSTANCE
          released_cleanly
        end

        def reset : Nil
          raise IO::Error.new("Closed stream: this response's request has finished") if retired?
          super
        end

        # Writes the status line and headers to the connection and sets the
        # handler `RequestLoop` hands the connection to, as one counted call
        # on the output (review 1, finding M2). Raises `IO::Error` once the
        # response's request has finished.
        def upgrade(&block : IO ->) : Nil
          raise IO::Error.new("Closed stream: this response's request has finished") if retired?
          slot_output.counted_call do
            raise IO::Error.new("Closed stream: this response's request has finished") if retired?
            super(&block)
          end
        end

        # Sets the handler `RequestLoop` hands the connection to. Raises
        # `IO::Error` once the response's request has finished. The loop
        # reads the handler once, before it retires the response, so a
        # handler set after that read is never used.
        def upgrade_handler=(handler : (IO ->)?) : (IO ->)?
          raise IO::Error.new("Closed stream: this response's request has finished") if retired?
          super
        end

        def respond_with_status(status : HTTP::Status, message : String? = nil) : Nil
          raise IO::Error.new("Closed stream: this response's request has finished") if retired?
          super
        end

        # Fails the build, naming what changed, when this Crystal's
        # `HTTP::Server::Response` no longer has the internals this response
        # builds on (design section 3.2).
        private def check_stdlib_internals : Nil
          \{% begin %}
            \{% list_of_ivars = @type.instance_vars %}
            \{% for expected in [{"io", "IO"}, {"original_output", "HTTP::Server::Response::Output"}, {"output", "IO"}, {"wrote_headers", "Bool"}] %}
              \{% ivar = list_of_ivars.find { |var| var.name.stringify == expected[0] } %}
              \{% unless ivar && ivar.type.stringify == expected[1] %}
                \{% raise "Amber::Server::SlotResponse needs @#{expected[0].id} : #{expected[1].id} from HTTP::Server::Response, which Crystal #{Crystal::VERSION} changed; request slots cannot be built on it" %}
              \{% end %}
            \{% end %}
          \{% end %}
        end
      end
    {% end %}
  end
end
