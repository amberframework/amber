require "string_pool"

module Amber::Schema::CBOR
  extend self

  MAX_BODY_BYTES = 1_048_576
  MAX_DEPTH      =        32
  MAX_ITEMS      =    16_384
  MAX_TEXT_BYTES = 1_048_576

  NULL_BYTE  = 0xf6_u8
  TRUE_BYTE  = 0xf5_u8
  FALSE_BYTE = 0xf4_u8

  # The longest response `write_sized_json` encodes before it writes it.
  SINGLE_WRITE_BYTES = 1_024

  private CANONICAL_ORDER_STACK_KEYS = 32

  class DecodeError < RequestParseError
    def initialize(message : String)
      super("Invalid CBOR: #{message}", "invalid_cbor")
    end
  end

  # Decodes a CBOR map from *io*. With *max_document_body_bytes*, a body
  # longer than that raises `Amber::Exceptions::ParameterLimitExceeded`,
  # checked before any declared length is allocated.
  # Every fault in the client's bytes, and a body that cannot be read (see
  # `Amber::Support::RefusedBody`), raises `DecodeError`; any other error is
  # raised as it is, so it is answered as a server error rather than a 400.
  # `HTTP::Server::ClientError` goes through untouched too (see
  # `Amber::Pipe::Error#call`).
  def decode_object(io : IO, max_document_body_bytes : UInt32? = nil) : Hash(String, JSON::Any)
    value = BufferedBody.read(io) do |body|
      reader = Reader.new(body, document_limit: max_document_body_bytes)
      document = reader.read_json
      reader.finish!
      document
    end
    value.as_h? || raise DecodeError.new("request body must be a map")
  rescue ex
    raise ex unless Amber::Support::RefusedBody.read_failure?(ex, io)
    raise DecodeError.new(Amber::Support::RefusedBody.text_for_client(Amber::Support::RefusedBody::UNREADABLE, ex))
  end

  def encode(data : Hash(String, JSON::Any)) : Bytes
    value = JSON::Any.new(data)
    bytes = Bytes.new(encoded_size(value))
    write_json(ByteWriter.new(bytes), value)
    bytes
  end

  # Decodes a CBOR map held in *bytes*, as `decode_object(io)` does.
  def decode_object(bytes : Bytes, max_document_body_bytes : UInt32? = nil) : Hash(String, JSON::Any)
    decode_object(ByteReader.new(bytes), max_document_body_bytes)
  end

  # :nodoc:
  # Writes into a buffer of a known size, as `IO::Memory.new(bytes)` does,
  # with less to allocate; writing past its end raises.
  class ByteWriter < IO
    @position = 0

    def initialize(@bytes : Bytes)
    end

    def read(slice : Bytes) : NoReturn
      raise IO::Error.new("ByteWriter is write-only")
    end

    def write(slice : Bytes) : Nil
      raise IO::Error.new("CBOR output passed its sized buffer") if slice.size > @bytes.size - @position
      slice.copy_to(@bytes.to_unsafe + @position, slice.size)
      @position += slice.size
    end

    def write_byte(byte : UInt8) : Nil
      raise IO::Error.new("CBOR output passed its sized buffer") if @position >= @bytes.size
      @bytes[@position] = byte
      @position += 1
    end

    # Whether every byte of the buffer has been written.
    def filled? : Bool
      @position == @bytes.size
    end
  end

  # :nodoc:
  # Reads a buffer already in memory, as `IO::Memory.new(bytes)` does, with
  # less to allocate.
  class ByteReader < IO
    @position = 0

    def initialize(@bytes : Bytes)
    end

    def read(slice : Bytes) : Int32
      count = Math.min(slice.size, @bytes.size - @position)
      (@bytes.to_unsafe + @position).copy_to(slice.to_unsafe, count)
      @position += count
      count
    end

    def read_byte : UInt8?
      return nil if @position >= @bytes.size
      byte = @bytes[@position]
      @position += 1
      byte
    end

    def write(slice : Bytes) : NoReturn
      raise IO::Error.new("ByteReader is read-only")
    end
  end

  # :nodoc:
  # Reads a request body out of the bytes its `IO` already has in memory.
  #
  # A CBOR document is mostly values of a few bytes, and a call to a request
  # body passes the deadline, the retirement check, the body's framing and
  # the connection's buffer. This reader takes the values out of the bytes
  # that one `IO#peek` shows, and moves the body past them with one `IO#skip`.
  # It copies nothing beyond what a value keeps.
  #
  # The decoding ends in the same read with the same error, and the body then
  # stands in the same place, as when every read reaches the body:
  #
  # - It peeks only for a read of one byte. That read would fill the body's
  #   empty buffer in the same way when the buffer holds four bytes or more
  #   (`IO::Buffered#read`); a longer one may go around the buffer.
  # - A read that takes the last byte that a peek shows, or asks for more, goes
  #   to the body itself and whole. A body with a limit shows at most one byte
  #   past it (`BoundedIO#peek`), so the body still refuses that byte itself.
  # - The body also answers the read at its end, which can move it past an end
  #   mark.
  #
  # The body stands where a direct read would have left it whenever the bytes
  # in hand run out and when `.read` ends, whether it returns or raises.
  class BufferedBody < IO
    # The bytes in hand: peeked and not read yet.
    @unread = Bytes.empty
    # The bytes read since the last peek, which the body still has to skip.
    @bytes_to_skip = 0_u32
    # Whether the body answers `#peek`; one that does not is read directly.
    @peeks = true
    # Whether a peek is in use: its last byte still waits in the body.
    @holds_a_peek = false

    # Yields a reader of *body* and returns what the block returns. A block
    # that raises leaves *body* past exactly the bytes it read.
    # collar: none, :nodoc: called by decode_object and decode_typed; cbor_buffered_body_spec.cr covers reads of 1 and 2 bytes and both sides of a body's limit
    def self.read(body : IO, & : IO -> T) : T forall T
      # Bytes in memory have no layers to spare.
      return yield body if body.is_a?(ByteReader)

      buffered_body = new(body)
      begin
        result = yield buffered_body
      rescue error
        # The body still has to move past the bytes that were read. What the
        # block raised goes to the caller, also when the body refuses to move.
        begin
          buffered_body.skip_read_bytes
        ensure
          raise error
        end
      end
      buffered_body.skip_read_bytes
      result
    end

    def initialize(@body : IO)
    end

    # `IO#read` fixes the `Int32`.
    # collar: none, :nodoc: the CBOR reader calls it; the walk in cbor_buffered_body_spec.cr covers it
    def read(slice : Bytes) : Int32
      return @body.read(slice) unless fill_for?(slice.size.to_u32)

      count = Math.min(slice.size, @unread.size)
      @unread.to_unsafe.copy_to(slice.to_unsafe, count)
      take(count.to_u32)
      count
    end

    # collar: none, :nodoc: the CBOR reader calls it; the walk in cbor_buffered_body_spec.cr covers it
    def read_byte : UInt8?
      return @body.read_byte unless fill_for?(1_u32)

      byte = @unread[0]
      take(1_u32)
      byte
    end

    # collar: none, :nodoc: IO requires it; a decoder never writes
    def write(slice : Bytes) : NoReturn
      raise IO::Error.new("Can't write to a request body")
    end

    # Moves the body past the bytes read from it.
    # collar: none, :nodoc: .read and #fill_for? call it; the walk in cbor_buffered_body_spec.cr covers it
    def skip_read_bytes : Nil
      count = @bytes_to_skip
      @bytes_to_skip = 0_u32
      @unread = Bytes.empty
      @holds_a_peek = false
      @body.skip(count) if count > 0
    end

    # Whether a read of *size* bytes is served whole from the bytes in hand,
    # which are peeked first when there are none and *size* is 1. When false,
    # nothing is in hand and the read belongs to the body.
    # collar: none, #read and #read_byte call it; cbor_buffered_body_spec.cr covers 1 and 2 bytes
    private def fill_for?(size : UInt32) : Bool
      return true if size <= @unread.size
      return false unless @peeks

      reaches_the_last_byte = @holds_a_peek
      skip_read_bytes
      return false if reaches_the_last_byte || size > 1

      peeked = @body.peek
      unless peeked
        @peeks = false
        return false
      end
      return false if peeked.size < 2

      @unread = peeked[0, peeked.size - 1]
      @holds_a_peek = true
    end

    private def take(count : UInt32) : Nil
      @unread += count
      @bytes_to_skip += count
    end
  end

  # :nodoc:
  # Writes *value*, which encodes to *size* bytes, to *io*. A value of up to
  # `SINGLE_WRITE_BYTES` is encoded on the stack first and reaches *io* in one
  # write, since each write to a response takes its lock and counts on its
  # buffer. A longer one is written piece by piece, so it needs no buffer of
  # its own size; its *size* is the caller's to get right and is not compared
  # with what is written.
  # collar: none, :nodoc: called by respond_with; cbor_buffered_body_spec.cr covers 1,024 and 1,025 bytes and a wrong size
  def write_sized_json(io : IO, value : JSON::Any, size : UInt32) : Nil
    return write_json(io, value) if size > SINGLE_WRITE_BYTES

    buffer = uninitialized UInt8[SINGLE_WRITE_BYTES]
    encoded = buffer.to_slice[0, size]
    writer = ByteWriter.new(encoded)
    write_json(writer, value)
    # An unfilled buffer still holds whatever the stack held.
    raise IO::Error.new("CBOR output did not fill its sized buffer") unless writer.filled?
    io.write(encoded)
  end

  def write_json(io : IO, value : JSON::Any) : Nil
    case raw = value.raw
    when Nil
      io.write_byte(NULL_BYTE)
    when Bool
      io.write_byte(raw ? TRUE_BYTE : FALSE_BYTE)
    when Int64
      write_int(io, raw)
    when Float64
      write_float(io, raw)
    when String
      write_text(io, raw)
    when Array(JSON::Any)
      write_head(io, 4_u8, raw.size.to_u64)
      raw.each { |item| write_json(io, item) }
    when Hash(String, JSON::Any)
      write_head(io, 5_u8, raw.size.to_u64)
      each_key_in_canonical_order(raw) do |key|
        write_text(io, key)
        write_json(io, raw[key])
      end
    end
  end

  # The number of bytes `write_json` writes for *value*, so a caller can
  # allocate the output once, or send a Content-Length before the body.
  def encoded_size(value : JSON::Any) : Int32
    case raw = value.raw
    when Nil, Bool
      1
    when Int64
      head_size(raw >= 0 ? raw.to_u64 : (-1_i128 - raw.to_i128).to_u64)
    when Float64
      float_size(raw).to_i32
    when String
      text_size(raw)
    when Array(JSON::Any)
      raw.sum(head_size(raw.size.to_u64)) { |item| encoded_size(item) }
    when Hash(String, JSON::Any)
      total = head_size(raw.size.to_u64)
      raw.each { |key, item| total += text_size(key) + encoded_size(item) }
      total
    else
      0
    end
  end

  # Returns the shortest exact wire size for a finite number (RFC 8949,
  # sections 4.1 and 4.2.1). Sizing rejects a non-finite value before any
  # part of a response is written.
  def float_size(value : Float32 | Float64) : UInt8
    raise ArgumentError.new("CBOR cannot encode non-finite JSON numbers") unless value.finite?
    return 9_u8 if value.abs > Float32::MAX
    single = value.to_f32
    return 9_u8 unless single.to_f64 == value
    half_bits(single) ? 3_u8 : 5_u8
  end

  # Returns the binary16 bits only when no significand bit is lost.
  # The sign is copied even for zero. Binary32 exponents 113 through
  # 142 rebase to the normal binary16 range of 1 through 30.
  private def half_bits(value : Float32) : UInt16?
    bits = value.unsafe_as(UInt32)
    sign = (bits >> 16) & 0x8000_u32
    return sign.to_u16 if bits & 0x7fff_ffff_u32 == 0

    exponent = (bits >> 23) & 0xff_u32
    fraction = bits & 0x007f_ffff_u32
    case exponent
    when 113_u32..142_u32
      return nil unless fraction & 0x1fff_u32 == 0
      (sign | ((exponent - 112_u32) << 10) | (fraction >> 13)).to_u16
    when 103_u32..112_u32
      # Subnormals store the leading bit explicitly in units of 2^-24.
      significand = 0x0080_0000_u32 | fraction
      shift = 126_u32 - exponent
      reduced = significand >> shift
      return nil unless (reduced << shift) == significand
      (sign | reduced).to_u16
    else
      # Below 103 the value underflows binary16; above 142 it overflows.
      nil
    end
  end

  # :nodoc:
  def head_size(value : UInt64) : Int32
    if value < 24_u64
      1
    elsif value <= UInt8::MAX
      2
    elsif value <= UInt16::MAX
      3
    elsif value <= UInt32::MAX
      5
    else
      9
    end
  end

  # :nodoc:
  def text_size(value : String) : Int32
    head_size(value.bytesize.to_u64) + value.bytesize
  end

  # Yields the keys of *map* in the deterministic order every encoder here
  # uses: shorter keys first, then bytewise (RFC 8949 section 4.2.3,
  # length-first deterministic order). A map already in
  # that order is walked as it is; up to 32 keys are sorted on the stack.
  def each_key_in_canonical_order(map : Hash(String, V), & : String ->) forall V
    if keys_in_canonical_order?(map)
      map.each_key { |key| yield key }
    elsif map.size <= CANONICAL_ORDER_STACK_KEYS
      stack_of_keys = uninitialized StaticArray(String, CANONICAL_ORDER_STACK_KEYS)
      count = 0
      map.each_key do |key|
        stack_of_keys[count] = key
        count += 1
      end
      list_of_keys = stack_of_keys.to_slice[0, count]
      list_of_keys.unstable_sort! { |left, right| compare_canonically(left, right) }
      list_of_keys.each { |key| yield key }
    else
      list_of_keys = map.keys
      list_of_keys.unstable_sort! { |left, right| compare_canonically(left, right) }
      list_of_keys.each { |key| yield key }
    end
  end

  # :nodoc:
  def compare_canonically(left : String, right : String) : Int32
    by_size = left.bytesize <=> right.bytesize
    by_size == 0 ? (left <=> right) : by_size
  end

  private def keys_in_canonical_order?(map : Hash(String, V)) : Bool forall V
    previous = nil.as(String?)
    map.each_key do |key|
      if earlier = previous
        return false if compare_canonically(earlier, key) > 0
      end
      previous = key
    end
    true
  end

  # Writes *value* in the shortest binary format that preserves its value
  # and sign. Rejects infinity and NaN before writing the initial byte.
  def write_float(io : IO, value : Float32 | Float64) : Nil
    raise ArgumentError.new("CBOR cannot encode non-finite JSON numbers") unless value.finite?
    # A narrowing conversion outside the Float32 range raises on Crystal.
    if value.abs <= Float32::MAX
      single = value.to_f32
      if single.to_f64 == value
        if half = half_bits(single)
          io.write_byte(0xf9_u8)
          io.write_bytes(half, IO::ByteFormat::BigEndian)
        else
          io.write_byte(0xfa_u8)
          io.write_bytes(single, IO::ByteFormat::BigEndian)
        end
        return
      end
    end
    io.write_byte(0xfb_u8)
    io.write_bytes(value.to_f64, IO::ByteFormat::BigEndian)
  end

  def write_head(io : IO, major : UInt8, value : UInt64) : Nil
    prefix = major << 5
    case value
    when 0_u64...24_u64
      io.write_byte(prefix | value.to_u8)
    when 24_u64..UInt8::MAX.to_u64
      io.write_byte(prefix | 24_u8)
      io.write_byte(value.to_u8)
    when (UInt8::MAX.to_u64 + 1)..UInt16::MAX.to_u64
      io.write_byte(prefix | 25_u8)
      io.write_bytes(value.to_u16, IO::ByteFormat::BigEndian)
    when (UInt16::MAX.to_u64 + 1)..UInt32::MAX.to_u64
      io.write_byte(prefix | 26_u8)
      io.write_bytes(value.to_u32, IO::ByteFormat::BigEndian)
    else
      io.write_byte(prefix | 27_u8)
      io.write_bytes(value, IO::ByteFormat::BigEndian)
    end
  end

  def write_int(io : IO, value : Int64) : Nil
    if value >= 0
      write_head(io, 0_u8, value.to_u64)
    else
      write_head(io, 1_u8, (-1_i128 - value.to_i128).to_u64)
    end
  end

  def write_bytes(io : IO, value : Bytes) : Nil
    write_head(io, 2_u8, value.size.to_u64)
    io.write(value)
  end

  def write_text(io : IO, value : String) : Nil
    write_head(io, 3_u8, value.bytesize.to_u64)
    io.write(value.to_slice)
  end

  class Reader
    private READ_CHUNK_BYTES  = 65_536
    private UNPOOLED_MAP_KEYS =     16

    @bytes_read = 0_u32
    # Holds a fixed-width argument, a float, or a short map key while it is
    # decoded; it lives inside the reader, so reading one allocates nothing.
    @scratch = StaticArray(UInt8, 64).new(0_u8)
    # Map keys, one String per distinct key, as JSON's lexer pools object
    # keys: a list of records shares its keys instead of copying them.
    @key_pool : StringPool? = nil
    @map_keys_read = 0

    # *document_limit* is the request's `max_document_body_bytes`; past it
    # the reader raises `Amber::Exceptions::ParameterLimitExceeded` rather
    # than `DecodeError`.
    def initialize(@io : IO, @max_bytes = MAX_BODY_BYTES, @document_limit : UInt32? = nil)
    end

    def read_json(depth : Int32 = 0) : JSON::Any
      raise DecodeError.new("nesting exceeds #{MAX_DEPTH}") if depth > MAX_DEPTH
      read_json_after(read_initial_byte, depth)
    end

    # :nodoc:
    # Reads the value whose initial byte, *initial*, was already read.
    def read_json_after(initial : UInt8, depth : Int32) : JSON::Any
      raise DecodeError.new("nesting exceeds #{MAX_DEPTH}") if depth > MAX_DEPTH
      major = initial >> 5
      additional = initial & 0x1f

      case major
      when 0, 1
        JSON::Any.new(read_int_after(initial))
      when 2
        raise DecodeError.new("byte strings are not a JSON-compatible schema value")
      when 3
        JSON::Any.new(read_text_body(text_length(read_argument(additional))))
      when 4
        count = checked_items(read_argument(additional))
        # Grown as elements arrive, not reserved from the declared count.
        list_of_values = [] of JSON::Any
        count.times { list_of_values << read_json(depth + 1) }
        JSON::Any.new(list_of_values)
      when 5
        count = checked_items(read_argument(additional))
        object = {} of String => JSON::Any
        count.times do
          key = read_map_key
          raise DecodeError.new("duplicate map key '#{key}'") if object.has_key?(key)
          object[key] = read_json(depth + 1)
        end
        JSON::Any.new(object)
      when 6
        read_argument(additional)
        read_json(depth + 1)
      else
        read_simple(additional)
      end
    end

    # :nodoc:
    # Reads the initial byte of the next value.
    def read_initial_byte : UInt8
      read_byte
    end

    # :nodoc:
    # Steps over any tags in front of a value, the way `read_json` does,
    # and answers the value's own initial byte and depth.
    def untagged(initial : UInt8, depth : Int32) : Tuple(UInt8, Int32)
      while initial >> 5 == 6
        read_argument(initial & 0x1f)
        depth += 1
        raise DecodeError.new("nesting exceeds #{MAX_DEPTH}") if depth > MAX_DEPTH
        initial = read_byte
      end
      {initial, depth}
    end

    def read_tag : UInt64
      major, argument = read_head
      raise DecodeError.new("expected tag") unless major == 6
      argument
    end

    def read_array_size : Int32
      read_array_size_after(read_byte)
    end

    # :nodoc:
    def read_array_size_after(initial : UInt8) : Int32
      raise DecodeError.new("expected array") unless initial >> 5 == 4
      checked_items(read_argument(initial & 0x1f))
    end

    def read_map_size : Int32
      read_map_size_after(read_byte)
    end

    # :nodoc:
    def read_map_size_after(initial : UInt8) : Int32
      raise DecodeError.new("expected map") unless initial >> 5 == 5
      checked_items(read_argument(initial & 0x1f))
    end

    def read_int : Int64
      read_int_after(read_byte)
    end

    # :nodoc:
    def read_int_after(initial : UInt8) : Int64
      case initial >> 5
      when 0
        integer = read_argument(initial & 0x1f)
        raise DecodeError.new("integer exceeds Int64") if integer > Int64::MAX.to_u64
        integer.to_i64
      when 1
        integer = read_argument(initial & 0x1f)
        raise DecodeError.new("negative integer exceeds Int64") if integer > Int64::MAX.to_u64
        -1_i64 - integer.to_i64
      else
        raise DecodeError.new("expected integer")
      end
    end

    # :nodoc:
    # Reads a non-negative integer up to UInt64's maximum, for a UInt64 field.
    def read_unsigned_after(initial : UInt8) : UInt64
      raise DecodeError.new("expected unsigned integer") unless initial >> 5 == 0
      read_argument(initial & 0x1f)
    end

    # :nodoc:
    # Reads a number as Float64: a finite float, or an integer, as
    # `JSON::Serializable` accepts an integer for a Float64 field.
    def read_float_after(initial : UInt8) : Float64
      case initial
      when 0xf9_u8
        value = read_float16
      when 0xfa_u8
        value = read_float32.to_f64
      when 0xfb_u8
        value = read_float64
      else
        return read_int_after(initial).to_f64 if initial >> 5 <= 1
        raise DecodeError.new("expected number")
      end
      raise DecodeError.new("non-finite float") unless value.finite?
      value
    end

    # :nodoc:
    def read_bool_after(initial : UInt8) : Bool
      case initial
      when TRUE_BYTE  then true
      when FALSE_BYTE then false
      else
        raise DecodeError.new("expected boolean")
      end
    end

    def read_bytes : Bytes
      major, argument = read_head
      raise DecodeError.new("expected byte string") unless major == 2
      length = blob_length(argument, "byte string")
      enforce_limit(length)
      read_exact(length)
    end

    # :nodoc:
    # Reads a byte string into *buffer*, the caller's own storage, and
    # answers the part of it the string fills; a string longer than *buffer*
    # is read into a new buffer instead, exactly as `read_bytes` reads it.
    def read_bytes_into(buffer : Bytes) : Bytes
      major, argument = read_head
      raise DecodeError.new("expected byte string") unless major == 2
      length = blob_length(argument, "byte string")
      enforce_limit(length)
      return read_exact(length) if length > buffer.size

      bytes = buffer[0, length]
      @io.read_fully(bytes)
      bytes
    rescue IO::EOFError
      raise DecodeError.new("unexpected end of input")
    end

    def read_text : String
      read_text_after(read_byte)
    end

    # :nodoc:
    # Reads a text string straight into its `String`, once.
    def read_text_after(initial : UInt8) : String
      raise DecodeError.new("expected text string") unless initial >> 5 == 3
      read_text_body(text_length(read_argument(initial & 0x1f)))
    end

    # :nodoc:
    # Reads a map key. Past the document's first 16 keys, a key of up to
    # 64 bytes comes from the reader's key pool, so a key repeated across a
    # list is one String, while a small document skips the pool's cost.
    def read_map_key : String
      length = read_text_length_after(read_byte)
      @map_keys_read += 1
      return fill_text(length) if length > @scratch.size || @map_keys_read <= UNPOOLED_MAP_KEYS

      key_bytes = @scratch.to_slice[0, length]
      read_text_bytes(key_bytes)
      key_pool = @key_pool ||= StringPool.new
      key_pool.get?(key_bytes) || checked_text(key_pool.get(key_bytes))
    end

    # :nodoc:
    # Reads a text string's head and answers its length in bytes, with
    # every bound checked and the bytes counted; the caller then reads
    # exactly that many with `read_text_bytes` or `read_text_body`.
    def read_text_length_after(initial : UInt8) : Int32
      raise DecodeError.new("expected text string") unless initial >> 5 == 3
      length = text_length(read_argument(initial & 0x1f))
      enforce_limit(length)
      length
    end

    # :nodoc:
    # Fills *buffer* with the next `buffer.size` bytes of a text string
    # whose length `read_text_length_after` already counted. It counts
    # nothing itself, so it is only ever called right after
    # `read_text_length_after`, with a buffer of exactly that length.
    def read_text_bytes(buffer : Bytes) : Nil
      @io.read_fully(buffer)
    rescue IO::EOFError
      raise DecodeError.new("unexpected end of input")
    end

    # :nodoc:
    # Reads a text string of *length* bytes whose count
    # `read_text_length_after` already took, in chunks past 64 KiB, and
    # checks it for UTF-8. It counts nothing itself, so it is only ever
    # called right after `read_text_length_after`.
    def read_counted_text(length : Int32) : String
      fill_text(length)
    end

    # :nodoc:
    # A `String` from text bytes already read, checked for UTF-8.
    def text_from(bytes : Bytes) : String
      checked_text(String.new(bytes))
    end

    def finish! : Nil
      if @io.read_byte
        enforce_limit(1)
        raise DecodeError.new("trailing bytes after document")
      end
    end

    private def read_head : Tuple(UInt8, UInt64)
      initial = read_byte
      {initial >> 5, read_argument(initial & 0x1f)}
    end

    private def text_length(length : UInt64) : Int32
      blob_length(length, "text string")
    end

    # Rejects a declared length past the document limit or the decoder's
    # cap before anything of that length is allocated.
    private def blob_length(length : UInt64, label : String) : Int32
      enforce_document_limit(length)
      raise DecodeError.new("#{label} exceeds #{MAX_TEXT_BYTES} bytes") if length > MAX_TEXT_BYTES
      length.to_i
    end

    # Reads a text string of *length* bytes into the `String` that keeps
    # them, with no copy between. A text past `READ_CHUNK_BYTES` arrives in
    # chunks first, and is copied once more into its `String`, so memory
    # grows with the bytes that arrive rather than with the declared length.
    private def read_text_body(length : Int32) : String
      enforce_limit(length)
      fill_text(length)
    end

    # Reads the *length* bytes of a text whose count was already taken.
    private def fill_text(length : Int32) : String
      return "" if length == 0
      return text_from(read_exact(length)) if length > READ_CHUNK_BYTES

      text = String.new(length) do |buffer|
        @io.read_fully(Slice.new(buffer, length))
        {length, 0}
      end
      checked_text(text)
    rescue IO::EOFError
      raise DecodeError.new("unexpected end of input")
    end

    private def checked_text(text : String) : String
      raise DecodeError.new("text is not valid UTF-8") unless text.valid_encoding?
      text
    end

    private def read_simple(additional : UInt8) : JSON::Any
      case additional
      when 20 then JSON::Any.new(false)
      when 21 then JSON::Any.new(true)
      when 22 then JSON::Any.new(nil)
      when 25, 26, 27
        JSON::Any.new(read_float_after(0xe0_u8 | additional))
      else
        raise DecodeError.new("unsupported simple or floating-point value")
      end
    end

    # RFC 8949 appendix D. Normal values have a bias of 15, compared
    # with 127 for binary32. Subnormals and both signed zeros are exact
    # multiples of 2^-24. The all-ones exponent is outside the JSON profile.
    private def read_float16 : Float64
      bits = IO::ByteFormat::BigEndian.decode(UInt16, read_fixed(2)).to_u32
      exponent = (bits >> 10) & 0x1f_u32
      fraction = bits & 0x03ff_u32
      raise DecodeError.new("non-finite float") if exponent == 31
      if exponent == 0
        magnitude = fraction.to_f64 / 16_777_216.0
        return bits & 0x8000_u32 == 0 ? magnitude : -magnitude
      end
      sign = (bits & 0x8000_u32) << 16
      single = sign | ((exponent + 112_u32) << 23) | (fraction << 13)
      single.unsafe_as(Float32).to_f64
    end

    private def read_float32 : Float32
      IO::ByteFormat::BigEndian.decode(Float32, read_fixed(4))
    end

    private def read_float64 : Float64
      IO::ByteFormat::BigEndian.decode(Float64, read_fixed(8))
    end

    private def read_argument(additional : UInt8) : UInt64
      case additional
      when 0_u8...24_u8 then additional.to_u64
      when 24_u8        then read_byte.to_u64
      when 25_u8        then IO::ByteFormat::BigEndian.decode(UInt16, read_fixed(2)).to_u64
      when 26_u8        then IO::ByteFormat::BigEndian.decode(UInt32, read_fixed(4)).to_u64
      when 27_u8        then IO::ByteFormat::BigEndian.decode(UInt64, read_fixed(8))
      else
        raise DecodeError.new("indefinite-length and reserved items are unsupported")
      end
    end

    private def checked_items(value : UInt64) : Int32
      raise DecodeError.new("collection exceeds #{MAX_ITEMS} items") if value > MAX_ITEMS
      value.to_i32
    end

    # Bytes of the document's own framing are counted once they are read,
    # so a body that ends early is reported as ending early.
    private def read_byte : UInt8
      byte = @io.read_byte || raise DecodeError.new("unexpected end of input")
      enforce_limit(1)
      byte
    end

    # Reads a fixed-width argument or float (at most 8 bytes) into the
    # reader's own buffer.
    private def read_fixed(length : Int32) : Bytes
      bytes = @scratch.to_slice[0, length]
      @io.read_fully(bytes)
      enforce_limit(length)
      bytes
    rescue IO::EOFError
      raise DecodeError.new("unexpected end of input")
    end

    # Reads *length* bytes, whose count `enforce_limit` already took. A
    # long value is read in chunks, so memory grows with the bytes that
    # arrive rather than with the declared length.
    private def read_exact(length : Int32) : Bytes
      if length <= READ_CHUNK_BYTES
        bytes = Bytes.new(length)
        @io.read_fully(bytes)
        return bytes
      end

      received = IO::Memory.new
      chunk = Bytes.new(READ_CHUNK_BYTES)
      remaining = length
      while remaining > 0
        count = @io.read(chunk[0, Math.min(remaining, READ_CHUNK_BYTES)])
        raise DecodeError.new("unexpected end of input") if count == 0
        received.write(chunk[0, count])
        remaining -= count
      end
      received.to_slice
    rescue IO::EOFError
      raise DecodeError.new("unexpected end of input")
    end

    # Raises `Amber::Exceptions::ParameterLimitExceeded` when reading
    # *increment* more bytes would pass the request's document limit. It
    # runs before the decoder's own caps, so an over-limit body is reported
    # as a limit error whatever it declares.
    private def enforce_document_limit(increment : UInt64) : Nil
      document_limit = @document_limit
      return unless document_limit
      remaining = document_limit > @bytes_read ? document_limit - @bytes_read : 0_u32
      if increment > remaining
        raise Amber::Exceptions::ParameterLimitExceeded.new("max_document_body_bytes", document_limit)
      end
    end

    private def enforce_limit(increment : Int32) : Nil
      enforce_document_limit(increment.to_u64)
      @bytes_read += increment
      raise DecodeError.new("body exceeds #{@max_bytes} bytes") if @bytes_read > @max_bytes
    end
  end
end

require "./cbor/typed_values"
require "./cbor/serializable"
