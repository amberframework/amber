require "http/content"

# Crystal before 1.22.3 reads a chunked request body with `read_line`, which
# accepts a line that ends in a bare LF instead of CRLF, and parses the chunk
# size and trailer loosely. A chunk-size line, a chunk delimiter, or a trailer
# line that ends in a bare LF (or a malformed chunk extension or size) is taken
# as valid, so whatever follows that line is read as the next request on a
# shared keep-alive connection (a request smuggling / desync). Crystal 1.22.3
# rewrote the reader to require CRLF everywhere and to parse the size line and
# its extensions strictly; this brings that reader over for the versions before
# it, so the same inputs are refused and the connection closes.
#
# The methods below are Crystal 1.22.3's own, with one deliberate exception:
# `read_trailer` adds each trailer through `HTTP::Headers#add?` and refuses an
# invalid one with `IO::Error`, where 1.22.3 raises `ArgumentError`. On Crystal
# before 1.22.0 `add?` checks only the value, so a trailer name is not checked
# there, as in beta.20. Every trailer line must end in CRLF on all versions.
#
# `HTTP::VALID_TOKEN_CHAR_MAP` arrived in 1.22.0, so it is defined here only for
# the versions before that; the reader itself is brought over for every version
# before 1.22.3, where the reader rewrite landed.
{% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
  module HTTP
    # :nodoc:
    VALID_TOKEN_CHAR_MAP = {% if compare_versions(Crystal::VERSION, "1.11.0") >= 0 %}
      {%
        table = (0x00..0xFF).map { 0_u8 }
        table['!'.ord] = 1_u8
        table['#'.ord] = 1_u8
        table['$'.ord] = 1_u8
        table['%'.ord] = 1_u8
        table['&'.ord] = 1_u8
        table['\''.ord] = 1_u8
        table['*'.ord] = 1_u8
        table['+'.ord] = 1_u8
        table['-'.ord] = 1_u8
        table['.'.ord] = 1_u8
        table['^'.ord] = 1_u8
        table['_'.ord] = 1_u8
        table['`'.ord] = 1_u8
        table['|'.ord] = 1_u8
        table['~'.ord] = 1_u8
        ('0'.ord..'9'.ord).each do |i|
          table[i] = 1_u8
        end
        ('A'.ord..'Z'.ord).each do |i|
          table[i] = 1_u8
        end
        ('a'.ord..'z'.ord).each do |i|
          table[i] = 1_u8
        end
      %}
      {% if compare_versions(Crystal::VERSION, "1.16.0") >= 0 %}
        Slice(UInt8).literal({{ table.splat }})
      {% else %}
        Slice.new({{ table }}.to_unsafe, {{ table.size }})
      {% end %}
    {% else %}
      table = Slice(UInt8).new(256)
      table[0x21] = 1
      table[0x23] = 1
      table[0x24] = 1
      table[0x25] = 1
      table[0x26] = 1
      table[0x27] = 1
      table[0x2a] = 1
      table[0x2b] = 1
      table[0x2d] = 1
      table[0x2e] = 1
      table[0x5e] = 1
      table[0x5f] = 1
      table[0x60] = 1
      table[0x7c] = 1
      table[0x7e] = 1
      (0x30..0x39).each do |i|
        table[i] = 1
      end
      (0x41..0x5a).each do |i|
        table[i] = 1
      end
      (0x61..0x7a).each do |i|
        table[i] = 1
      end
      table
    {% end %}
  end
{% end %}

{% if compare_versions(Crystal::VERSION, "1.22.3") < 0 %}
  class HTTP::ChunkedContent
    # Checks if the last read consumed a chunk and we
    # need to start consuming the next one.
    private def next_chunk
      return if @chunk_remaining > 0 || @received_final_chunk

      # As soon as we finish reading a chunk we return,
      # in case the following content is delayed (see #3270) and read the chunk
      # delimiter and next chunk start on the next call to `read`.
      read_crlf unless @chunk_remaining == -1 # -1 is the initial value

      chunk_size = read_chunk_size?
      raise IO::Error.new("Invalid HTTP chunked content: invalid chunk line") unless chunk_size

      @chunk_remaining = chunk_size
      if @chunk_remaining == 0
        read_trailer
        @received_final_chunk = true
      end
    end

    # always expect CRLF in chunk framing, reject lone LF
    private def read_crlf
      buf = uninitialized UInt8[2]
      size = @io.read_fully(buf.to_slice)

      unless crlf?(buf.to_slice[0, size])
        raise IO::Error.new("Invalid HTTP chunked content: expected CRLF")
      end
    end

    private def crlf?(bytes)
      bytes.size == 2 &&
        bytes[0] == '\r'.ord &&
        bytes[1] == '\n'.ord
    end

    private def read_chunk_size? : Int32?
      line = @io.read_line(@max_headers_size, chomp: false)

      # chunk-line MUST end with CRLF: https://errata.rfc-editor.org/eid7633/
      # read_line stopped at LF, so rejects lone LF by design
      return unless line.bytesize > 2 && crlf?(line.to_slice[-2, 2])

      bytes = line.to_slice[0...-2]
      chunk_size, digits = read_chunk_size_impl(bytes)
      return unless digits > 0

      bytes += digits
      case bytes.first?
      when nil
        # end-of-line
        chunk_size
      when ' '.ord, '\t'.ord, ';'.ord
        chunk_size if skip_chunk_ext?(bytes)
      else
        # invalid character, includes hexdigits in case of overflow
      end
    end

    private def read_chunk_size_impl(bytes) : {Int32, Int32}
      digits = 0
      chunk_size = 0_u32

      bytes.each do |byte|
        if chunk_size > 0x07ffffff
          # abort: the next digit would overflow, let read_chunk_size validate the rest
          break
        end

        case byte
        when ('0'.ord)..('9'.ord)
          digits += 1
          chunk_size = chunk_size << 4 | (byte &- '0'.ord)
        when ('a'.ord)..('f'.ord)
          digits += 1
          chunk_size = chunk_size << 4 | (10 &+ byte &- 'a'.ord)
        when ('A'.ord)..('F'.ord)
          digits += 1
          chunk_size = chunk_size << 4 | (10 &+ byte &- 'A'.ord)
        else
          break
        end
      end

      {chunk_size.to_i32!, digits}
    end

    private def skip_chunk_ext?(bytes)
      # chunk-ext = *( BWS ";" BWS chunk-ext-name [ BWS "=" BWS chunk-ext-val ] )
      bytes, bws = skip_whitespace(bytes)

      while byte = bytes.first?
        return false unless byte == ';'.ord

        bytes += 1 # consume ';'
        bytes, bws = skip_whitespace(bytes)

        # chunk-ext-name = token
        name = read_token(bytes)
        return false if name.empty?

        bytes += name.size
        bytes, bws = skip_whitespace(bytes)
        break unless byte = bytes.first?
        next unless byte == '='.ord

        bytes += 1 # consume '='
        bytes, bws = skip_whitespace(bytes)
        return false unless byte = bytes.first?

        # chunk-ext-val = token / quoted-string
        if byte == '"'.ord
          value = read_quoted_string(bytes)
          return false unless value
          bytes += value.size + 2
        else
          value = read_token(bytes)
          return false if value.empty?
          bytes += value.size
        end

        bytes, bws = skip_whitespace(bytes)
      end

      !bws
    end

    private def read_token(bytes : Bytes)
      bytes.each_with_index do |byte, index|
        if HTTP::VALID_TOKEN_CHAR_MAP.to_unsafe[byte] == 0
          return index > 0 ? bytes[0, index] : Bytes.empty
        end
      end
      bytes
    end

    private def read_quoted_string(bytes)
      backslash = false
      bytes += 1 # consume opening quote

      bytes.each_with_index do |byte, index|
        case byte
        when '"'.ord
          return bytes[0...index] unless backslash
          backslash = false
        when '\\'.ord
          backslash = !backslash
        when '\t'.ord, (' '.ord)..('~'.ord), 0x80..
          backslash = false
          # The next arm mirrors Crystal 1.22.3's reader and is never
          # reached: this arm already takes every byte from SP to '~'. It is
          # kept so this copy stays line for line with upstream.
        when '!'.ord, ('#'.ord)..('['.ord), (']'.ord)..('~'.ord)
          return if backslash
        else
          return
        end
      end
    end

    private def skip_whitespace(bytes)
      bws = false

      while byte = bytes.first?
        case byte
        when ' '.ord, '\t'.ord
          bws = true
          bytes += 1
        else
          break
        end
      end

      {bytes, bws}
    end

    private def read_trailer
      max_size = @max_headers_size

      while true
        line = @io.read_line(max_size + 2, chomp: false)

        # A trailer line must end with CRLF; a lone LF, or a line cut off at
        # max_size, is refused so its bytes cannot be read as the next request.
        unless line.bytesize >= 2 && crlf?(line.to_slice[-2, 2])
          raise IO::Error.new("Invalid HTTP chunked content: invalid trailer")
        end

        # An empty line (just CRLF) ends the trailer section.
        break if line.bytesize == 2

        max_size -= line.bytesize - 2
        # Mirrors Crystal 1.22.3's reader; never fires, because read_line
        # above returns at most max_size + 2 bytes, so a longer line already
        # failed the CRLF check. Kept as defense in depth.
        raise IO::Error.new("Trailing headers too long") if max_size < 0

        key, value = HTTP.parse_header(line.byte_slice(0, line.bytesize - 2))
        # `add?` refuses an invalid trailer with a false return, so the refusal
        # is an `IO::Error`.
        unless headers.add?(key, value)
          raise IO::Error.new("Invalid HTTP chunked content: invalid trailer")
        end
      end
    end
  end
{% end %}
