module Amber::Support
  # :nodoc:
  #
  # The one rule for an exception raised while Amber reads a request body. The
  # answer is 400 only for a fault known to come from the client's bytes:
  #
  # * an error of Amber's own that already is an answer: `Exceptions::BadRequest`
  #   (which covers every limit) and `Schema::RequestParseError`
  # * a body that cannot be read: `.read_failure?`
  # * a syntax error of a format Amber reads, or the class a registered parser
  #   raises: `.syntax_error?`
  # * `InvalidByteSequenceError` from a registered parser, when the body it was
  #   given is not UTF-8. The class alone says nothing: the parser may have
  #   read other text that is broken
  #
  # Every other exception is a fault of the server. It is raised on as it is
  # and answered with 500, a fixed text and a request id (decision record 0047).
  #
  # Another library's text can name hosts, paths or code, so it goes to the
  # log, and the client gets a text Amber wrote and the id of the log line.
  # Development shows both.
  module RefusedBody
    MALFORMED           = "Malformed request body"
    MALFORMED_MULTIPART = "The multipart body is malformed"
    UNREADABLE          = "The request body could not be read"

    # Returns what to raise for *exception*, raised while something read a
    # body through *source*: a `BadRequest` for a fault in the client's bytes,
    # with *text* for a syntax error, and otherwise the
    # exception itself. A library may wrap the failure of a read in an error
    # of its own; the failure *source* remembers decides then.
    def self.error_for(exception : Exception, source : Router::Parsers::BoundedIO, text : String = MALFORMED) : Exception
      return exception if an_answer?(exception)

      if exception.is_a?(InvalidByteSequenceError)
        return source.holds_invalid_utf8? ? malformed(text, exception) : exception
      end

      if failure = source.failure_behind(exception)
        return failure if an_answer?(failure)
        return read_failure?(failure, source) ? unreadable(exception) : exception
      end

      syntax_error?(exception) ? malformed(text, exception) : exception
    end

    # Returns the 400 for a body that breaks the syntax of its format, with
    # *text*, one of the texts above.
    def self.malformed(text : String, exception : Exception) : Exceptions::BadRequest
      Exceptions::BadRequest.new(text_for_client(text, exception))
    end

    # Returns the 400 for a body that could not be read because of *exception*.
    def self.unreadable(exception : Exception) : Exceptions::BadRequest
      Exceptions::BadRequest.new(text_for_client(UNREADABLE, exception))
    end

    # Whether *exception*, raised by reading *source*, comes from the client:
    # bad chunked framing, a body that ends early, a lost connection
    # (over HTTPS too, where Beryl raises an `IO::Error`), or compressed bytes
    # that do not inflate. An I/O error of a file on this server, such as
    # Amber's own copy of an upload, is the server's.
    def self.read_failure?(exception : Exception, source : IO?) : Bool
      return true if exception.is_a?(IO::EOFError) || compression_error?(exception)
      exception.is_a?(IO::Error) && !reads_a_file?(source)
    end

    # Whether the class of *exception* says that the client's bytes break the
    # syntax of their format. Subclasses count; a cause does not, so a library
    # that wraps such an error is not taken for the format itself.
    def self.syntax_error?(exception : Exception) : Bool
      return true if exception.is_a?(Schema::MalformedBodyError) || exception.is_a?(JSON::ParseException)
      return true if exception.is_a?(MIME::Multipart::Error) || exception.is_a?(HTTP::FormData::Error)
      # Only an application that requires "xml" has the class.
      {% if @top_level.has_constant?("XML") && XML.has_constant?("Error") %}
        return true if exception.is_a?(::XML::Error)
      {% end %}
      compression_error?(exception)
    end

    # Logs *exception* with a new request id and returns the text for the
    # client: *summary*, one of the texts above, and that id.
    def self.text_for_client(summary : String, exception : Exception) : String
      request_id = ServerFault.new_request_id
      ::Log.for("error").warn(exception: LoggedException.for(exception)) { "#{summary} - Request ID: #{request_id}" }
      return "#{summary}: #{exception.message}" if ServerFault.shows_details?

      "#{summary} (request ID #{request_id})"
    end

    # `HTTP::Server::ClientError` is not an answer, but it goes through
    # untouched as one does (see `Amber::Pipe::Error#call`).
    private def self.an_answer?(exception : Exception) : Bool
      exception.is_a?(Exceptions::BadRequest) || exception.is_a?(Schema::RequestParseError) || exception.is_a?(HTTP::Server::ClientError)
    end

    # Covers each `Compress` format the program contains, which is none when
    # it is built with `-Dwithout_zlib`.
    private def self.compression_error?(exception : Exception) : Bool
      {% if @top_level.has_constant?("Compress") %}
        {% for name in Compress.constants %}
          {% format = Compress.constant(name) %}
          {% if format.is_a?(TypeNode) && format.has_constant?("Error") %}
            return true if exception.is_a?(::Compress::{{ name.id }}::Error)
          {% end %}
        {% end %}
      {% end %}
      false
    end

    # Whether the bytes *source* hands out come from a file, seen through the
    # readers Amber puts around a body.
    private def self.reads_a_file?(source : IO?) : Bool
      reader = source.as(IO?)
      while reader
        return true if reader.is_a?(::File)
        if reader.is_a?(Router::Parsers::BoundedIO)
          reader = reader.wrapped_io
        elsif reader.is_a?(Router::Parsers::ChainedReader)
          reader = reader.current_reader?
        else
          return false
        end
      end
      false
    end
  end
end
