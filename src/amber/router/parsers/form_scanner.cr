require "mica/encoding"

module Amber::Router::Parsers
  # Splits a URL-encoded stream into decoded key and value pairs the way
  # the WHATWG URL Standard's `application/x-www-form-urlencoded` parser
  # does (section 5.1): only `&` separates pairs, so `;` stays part of a
  # key or value, an empty pair is skipped, and `+` is a space. It
  # enforces the byte limits of `Amber::Configuration::ParamsConfig` as
  # the bytes arrive.
  #
  # The stream is read in blocks no larger than the remaining body
  # allowance, and a raw key or value is rejected once it is longer than
  # three times its decoded limit (percent-encoding uses at most three bytes
  # per decoded byte). Nothing is decoded until its raw form is within
  # bounds; `ParamBudget#admit!` then checks the exact decoded lengths.
  class FormScanner
    private AMPERSAND  = '&'.ord.to_u8
    private EQUALS     = '='.ord.to_u8
    private BLOCK_SIZE = 4_096

    @raw_key = IO::Memory.new
    @raw_value = IO::Memory.new
    @in_value = false

    def initialize(@io : IO, @limits : Amber::Configuration::ParamsConfig)
    end

    def each_pair(& : String, String ->) : Nil
      allowance = @limits.max_form_body_bytes
      max_raw_key = 3_u64 * @limits.max_key_bytes
      max_raw_value = 3_u64 * @limits.max_value_bytes
      # On the fiber stack, so a scan allocates no block buffer on the heap.
      buffer = uninitialized UInt8[BLOCK_SIZE]
      block = buffer.to_slice

      loop do
        # One byte past the allowance tells an over-limit body from a full one.
        count = @io.read(block[0, allowance < BLOCK_SIZE ? allowance.to_i32 + 1 : BLOCK_SIZE])
        break if count == 0

        # Compare before subtracting so the allowance never passes below 0.
        exceed!("max_form_body_bytes", @limits.max_form_body_bytes) if count > allowance
        allowance -= count

        block[0, count].each do |byte|
          if byte == AMPERSAND
            finish_pair { |key, value| yield key, value }
          elsif byte == EQUALS && !@in_value
            @in_value = true
          elsif @in_value
            @raw_value.write_byte(byte)
            exceed!("max_value_bytes", @limits.max_value_bytes) if @raw_value.size > max_raw_value
          else
            @raw_key.write_byte(byte)
            exceed!("max_key_bytes", @limits.max_key_bytes) if @raw_key.size > max_raw_key
          end
        end
      end

      finish_pair { |key, value| yield key, value }
    end

    # A segment with no `=` is a key with an empty value; an empty segment
    # (`a=1&&b=2`) is skipped, as the WHATWG parser skips an empty sequence.
    private def finish_pair(& : String, String ->) : Nil
      if @in_value || @raw_key.size > 0
        key = decode_field(@raw_key.to_s)
        value = decode_field(@raw_value.to_s)
        yield key, value
      end
      @raw_key.clear
      @raw_value.clear
      @in_value = false
    end

    # WHATWG URL §5.1 decodes UTF-8 after percent decoding and keeps
    # the BOM. A truncated sequence consumes one replacement character.
    private def decode_field(raw : String) : String
      decoded = URI.decode_www_form(raw)
      return decoded if decoded.valid_encoding?

      Mica::Encoding.decode(decoded.to_slice, Mica::Encoding::Codec::UTF8)
    end

    private def exceed!(limit_name : String, limit_value : UInt64) : NoReturn
      raise Amber::Exceptions::ParameterLimitExceeded.new(limit_name, limit_value)
    end
  end
end
