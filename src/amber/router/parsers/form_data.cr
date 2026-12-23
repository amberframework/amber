require "mica/encoding"

module Amber::Router::Parsers
  module FormData
    # Parses a URL-encoded request body, checking each pair as it streams
    # and charging *budget* (the request's own budget by default).
    #
    # A `charset` declared in the `Content-Type` is decoded to UTF-8 while
    # the body streams, as `HTTP::Request#form_params` does in Crystal. The
    # charset must be a label `EncodingLabel` resolves; any other raises
    # `Amber::Exceptions::UnsupportedCharset`.
    #
    # Amber parses the form before the action runs (the CSRF pipe reads
    # `_csrf` from `params`), which drains the body. The bytes the parse
    # reads are kept and put back into `request.body`, so the action reads
    # exactly what the client sent. The parse never reads more than
    # `max_form_body_bytes`, which bounds the kept copy; a body whose
    # declared `Content-Length` is already over that limit is rejected
    # without keeping anything.
    def self.parse(request : HTTP::Request, budget : ParamBudget = request.param_budget) : HTTP::Params
      body = request.body
      return HTTP::Params.new unless body

      max_form_body_bytes = budget.limits.max_form_body_bytes.to_i64
      declared_length = request.declared_content_length
      if declared_length && declared_length > max_form_body_bytes
        return parse_stream(request, body, budget)
      end

      recorder = RecordingReader.new(body, first_block_bytes: RecordingReader.first_block_bytes(declared_length))
      form = parse_stream(request, recorder, budget)
      request.body = recorder.recorded_body
      form
    end

    # :nodoc:
    # Reads *body*, declared to be *declared_length* bytes long, into memory.
    # A body longer than that is returned as the bytes read so far followed
    # by the rest.
    def self.copy_body(body : IO, declared_length : Int64) : IO
      copy = IO::Memory.new(RecordingReader.first_block_bytes(declared_length))
      copied_length = ::IO.copy(body, copy, declared_length + 1)
      copy.rewind
      copied_length > declared_length ? ChainedReader.new([copy, body] of IO) : copy
    rescue ex : IO::Error
      raise_unreadable_body(ex)
    end

    # :nodoc:
    # Parses *body* with the charset *request* declares.
    def self.parse_stream(request : HTTP::Request, body : IO, budget : ParamBudget) : HTTP::Params
      charset = declared_charset(request)
      return budget.parse_form(body) unless charset

      # Refused before a byte of the body is read or any decoder is opened.
      encoding = EncodingLabel.resolve?(charset)
      raise Amber::Exceptions::UnsupportedCharset.new unless encoding
      return budget.parse_form(body) if encoding.utf8?

      # WHATWG Encoding §6. Keep the raw and decoded byte limits on
      # opposite sides of the decoder. An incomplete character can span reads.
      raw_body = BoundedIO.new(body, budget.limits.max_form_body_bytes.to_i64, "max_form_body_bytes")
      codec = Mica::Encoding.lookup!(encoding.name)
      budget.parse_form(UTF8Reader.new(raw_body, codec.decoder(Mica::Encoding::ErrorMode::Replacement)))
    rescue ex : IO::Error
      raise_unreadable_body(ex)
    end

    # Nothing but the client's body is read in this module, so an `IO::Error`
    # is answered with 400.
    private def self.raise_unreadable_body(ex : IO::Error) : NoReturn
      raise Amber::Exceptions::BadRequest.new(Amber::Support::RefusedBody.text_for_client(Amber::Support::RefusedBody::UNREADABLE, ex))
    end

    private def self.declared_charset(request : HTTP::Request) : String?
      content_type = request.headers["Content-Type"]?
      return unless content_type
      media_type = MIME::MediaType.parse?(content_type)
      return unless media_type
      media_type["charset"]?
    end

    # Reads *io* and keeps every byte it hands out, so a parsed body can be
    # put back into the request. Whatever reads through it bounds the copy.
    # The first block fits the declared length (at least 512 bytes, at most
    # 64 KiB) and later blocks are 64 KiB, so keeping the bytes allocates
    # about as much as was read, with no growth by doubling.
    private class RecordingReader < IO
      private BLOCK_BYTES          = 65_536
      private SMALLEST_BLOCK       =    512
      private UNKNOWN_LENGTH_BLOCK =  4_096

      @list_of_blocks = [] of Bytes
      @block : Bytes = Bytes.empty
      @block_used = 0

      def initialize(@io : IO, @first_block_bytes : Int32)
      end

      # The first block's size for a body of *declared_length* bytes.
      def self.first_block_bytes(declared_length : Int64?) : Int32
        return UNKNOWN_LENGTH_BLOCK unless declared_length
        declared_length.clamp(SMALLEST_BLOCK.to_i64, BLOCK_BYTES.to_i64).to_i32
      end

      def read(slice : Bytes) : Int32
        count = @io.read(slice)
        keep(slice[0, count])
        count
      end

      def write(slice : Bytes) : Nil
        raise IO::Error.new("RecordingReader is read-only")
      end

      # A reader over the bytes read so far, from their start.
      def recorded_body : IO
        last_index = @list_of_blocks.size - 1
        list_of_readers = @list_of_blocks.map_with_index do |block, index|
          used = index == last_index ? @block_used : block.size
          # Read-only, passed positionally: Crystal 1.20 names the parameter
          # `writeable` and 1.21 `writable`.
          IO::Memory.new(block[0, used], false).as(IO)
        end
        ChainedReader.new(list_of_readers)
      end

      private def keep(bytes : Bytes) : Nil
        remaining = bytes
        until remaining.empty?
          if @block_used == @block.size
            @block = Bytes.new(@list_of_blocks.empty? ? @first_block_bytes : BLOCK_BYTES)
            @block_used = 0
            @list_of_blocks << @block
          end
          taken = Math.min(@block.size - @block_used, remaining.size)
          remaining[0, taken].copy_to(@block + @block_used)
          @block_used += taken
          remaining += taken
        end
      end
    end

    # Keeps any decoded bytes that did not fit the scanner's last read.
    # The final empty input flushes a pending lead byte exactly once.
    private class UTF8Reader < IO
      @pending_utf8 = Bytes.empty
      @source_finished = false

      # Reads bounded raw bytes from *io* and retains *form_decoder* across
      # reads so a character can span several input chunks.
      def initialize(@io : BoundedIO, @form_decoder : Mica::Encoding::Decoder)
      end

      def read(slice : Bytes) : Int32
        return 0 if slice.empty?

        buffer = uninitialized UInt8[4_096]
        while @pending_utf8.empty?
          return 0 if @source_finished
          count = @io.read(buffer.to_slice).to_u16
          @source_finished = count == 0_u16
          @pending_utf8 = @form_decoder.decode(buffer.to_slice[0_u8, count], last: @source_finished).to_slice
        end

        # Mica bounds one 4,096-byte block at 3 * 4,096 + 3 UTF-8 bytes.
        written = Math.min(slice.size, @pending_utf8.size).to_u16
        slice.copy_from(@pending_utf8[0_u8, written])
        @pending_utf8 = @pending_utf8[written..]
        written.to_i32
      end

      def write(slice : Bytes) : Nil
        raise IO::Error.new("UTF8Reader is read-only")
      end
    end

    def self.parse_part(input : IO, limits : Amber::Configuration::ParamsConfig = Amber.settings.params) : HTTP::Params
      ParamBudget.new(limits).parse_form(input)
    end

    def self.parse_part(input : String, limits : Amber::Configuration::ParamsConfig = Amber.settings.params) : HTTP::Params
      parse_part(IO::Memory.new(input), limits)
    end

    def self.parse_part(input : Nil, limits : Amber::Configuration::ParamsConfig = Amber.settings.params) : HTTP::Params
      HTTP::Params.new
    end
  end
end
