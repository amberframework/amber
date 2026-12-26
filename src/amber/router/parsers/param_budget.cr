require "json"

module Amber::Router::Parsers
  # Enforces `Amber::Configuration::ParamsConfig` while one request's
  # parameters are parsed.
  #
  # Create one budget per request and pass it to every parsing step for that
  # request: the parameter count and the array padding are cumulative. Each
  # check raises `Amber::Exceptions::ParameterLimitExceeded`, which Amber
  # answers with `400 Bad Request`.
  #
  # ```
  # budget = Amber::Router::Parsers::ParamBudget.new
  # budget.admit!("items[3]", "x")
  # list_of_items = [] of String?
  # index = budget.reserve_array_slot!(list_of_items, "3", nil)
  # list_of_items[index] = "x"
  # ```
  class ParamBudget
    # Bodies are read through an 8 KiB buffer on the fiber stack, so reading a
    # small body allocates nothing beyond the result. (A heap buffer here cost
    # every JSON request a 64 KiB allocation.)
    private SCRATCH_BYTES = 8_192
    private OPEN_BRACKET  = '['.ord.to_u8
    private CLOSE_BRACKET = ']'.ord.to_u8
    private DOT           = '.'.ord.to_u8
    private MAX_DIGITS    = 10

    getter limits : Amber::Configuration::ParamsConfig
    getter param_count : UInt32 = 0_u32
    getter padding_used : UInt32 = 0_u32

    def initialize(@limits : Amber::Configuration::ParamsConfig = Amber.settings.params)
    end

    # Records one parameter and checks its name and value: the name's
    # length and nesting depth, and the value's length. Every query, form
    # and multipart pair passes through here before any reader sees it.
    # Bracket indices are checked where a parser reserves an array slot
    # (`reserve_array_slot!`), so a field named by record id, such as
    # `users[1700000][name]`, stays an ordinary parameter.
    def admit!(key : String, value : String? = nil) : Nil
      # Compare before incrementing so the count can never overflow.
      exceed!("max_params", limits.max_params) if @param_count >= limits.max_params
      @param_count += 1
      check_key_shape!(key)
      check_value!(value) if value
    end

    def check_key!(key : String) : Nil
      exceed!("max_key_bytes", limits.max_key_bytes) if key.bytesize > limits.max_key_bytes
    end

    def check_value!(value : String) : Nil
      exceed!("max_value_bytes", limits.max_value_bytes) if value.bytesize > limits.max_value_bytes
    end

    # Checks a key's length and nesting depth without splitting it, so a
    # hostile key is rejected before any segment array is built.
    def check_key_shape!(key : String) : Nil
      check_key!(key)
      check_depth!(nested_segment_count(key))
    end

    # Checks the number of segments in one key, such as 3 for `a[b][c]`.
    def check_depth!(segment_count : UInt32) : Nil
      exceed!("max_nesting_depth", limits.max_nesting_depth) if segment_count > limits.max_nesting_depth
    end

    # Rejects a bracketed key segment written as a negative integer, such as
    # the `-1` in `items[-1]`. Callers pass only bracketed segments.
    def check_segment!(segment : String) : Nil
      invalid_index! if negative_integer?(segment)
    end

    # Converts the digits of a bracket index and makes room for it in
    # *array*, appending *filler* (the same value each time) until the index fits.
    #
    # Returns the index, now within `array.size`. The index must be at most
    # `max_array_index` and at most `max_array_index_gap` past the end of the
    # array, and the *filler* entries added to reach it count toward
    # `max_array_padding`.
    def reserve_array_slot!(array : Array(T), digits : String, filler : T) : UInt32 forall T
      index = parse_index(digits)
      invalid_index! unless index

      # Each subtraction takes the smaller number from the larger one, so none
      # can pass below 0, and no sum can overflow, for any setting.
      if index > array.size
        padding = index - array.size
        gap = limits.max_array_index_gap
        exceed!("max_array_index_gap", gap) if padding > gap

        most_padding = limits.max_array_padding
        exceed!("max_array_padding", most_padding) if padding > most_padding || @padding_used > most_padding - padding
        @padding_used += padding
      end

      while array.size <= index
        array << filler
      end
      index
    end

    # Reads at most *max_bytes* from *io*, raising when more remain.
    #
    # Each block is read into a fixed scratch buffer and checked against the
    # remaining allowance before it is kept, so an over-limit body never
    # grows the result past the limit. A body that fits in the scratch
    # buffer becomes the result directly; only a longer one is gathered in
    # an `IO::Memory`.
    def read_bounded(io : IO, max_bytes : UInt32, limit_name : String) : String
      # A String holds at most Int32::MAX bytes.
      cap = Math.min(max_bytes, Int32::MAX.to_u32 - 1)
      buffer = uninitialized UInt8[SCRATCH_BYTES]
      scratch = buffer.to_slice
      filled = 0_u32

      while filled < SCRATCH_BYTES && (count = io.read(scratch + filled)) > 0
        filled += count
        exceed!(limit_name, max_bytes) if filled > cap
      end
      return String.new(scratch[0, filled]) if filled < SCRATCH_BYTES

      kept = IO::Memory.new(SCRATCH_BYTES * 2)
      kept.write(scratch)
      total = filled
      while (count = io.read(scratch)) > 0
        total += count
        exceed!(limit_name, max_bytes) if total > cap
        kept.write(scratch[0, count])
      end
      kept.to_s
    end

    # Reads a JSON or other document body, bounded by
    # `max_document_body_bytes`. A body that cannot be read raises
    # `Amber::Exceptions::BadRequest` (see `Amber::Support::RefusedBody`).
    def read_document(io : IO?) : String
      return "" unless io
      read_bounded(io, limits.max_document_body_bytes, "max_document_body_bytes")
    rescue ex
      raise Amber::Support::RefusedBody.read_failure?(ex, io) ? Amber::Support::RefusedBody.unreadable(ex) : ex
    end

    # Reads and discards at most *max_bytes* from *io* through a fixed
    # scratch buffer, raising when more remain.
    def skip_bounded(io : IO, max_bytes : UInt32, limit_name : String) : Nil
      buffer = uninitialized UInt8[SCRATCH_BYTES]
      scratch = buffer.to_slice
      total = 0_u32
      while (count = io.read(scratch)) > 0
        # Compare before adding so the total can never overflow.
        exceed!(limit_name, max_bytes) if count > max_bytes - total
        total += count
      end
    end

    # Reads one field value, bounded by `max_value_bytes`.
    def read_value(io : IO) : String
      read_bounded(io, limits.max_value_bytes, "max_value_bytes")
    end

    # Reads one uploaded file into memory, bounded by `max_file_bytes`.
    def read_file(io : IO) : String
      read_bounded(io, limits.max_file_bytes, "max_file_bytes")
    end

    # Yields each decoded pair of a URL-encoded stream after admitting it.
    #
    # `FormScanner` reads the stream in small blocks, never past the
    # remaining `max_form_body_bytes` allowance, and rejects a raw key or
    # value as soon as it grows past what its limit could decode to.
    def each_form_pair(io : IO, & : String, String ->) : Nil
      FormScanner.new(io, limits).each_pair do |key, value|
        admit!(key, value)
        yield key, value
      end
    end

    # Decodes a URL-encoded stream into `HTTP::Params`, checking every pair.
    def parse_form(io : IO) : HTTP::Params
      params = HTTP::Params.new
      each_form_pair(io) { |key, value| params.add(key, value) }
      params
    end

    # Counts the most segments any schema parser splits a key into: non-empty
    # runs between `[` and `]`, or dot-separated parts. A parser splits on
    # dots when the key has no bracketed segment, and also when it lacks one
    # of the two bracket characters (`a.b.c[x` has no `]`), so the dot count
    # applies to both shapes.
    private def nested_segment_count(key : String) : UInt32
      bracket_segment_count = 0_u32
      dot_count = 0_u32
      has_open_bracket = false
      has_close_bracket = false
      in_segment = false
      key.each_byte do |byte|
        if byte == OPEN_BRACKET
          has_open_bracket = true
          in_segment = false
        elsif byte == CLOSE_BRACKET
          has_close_bracket = true
          in_segment = false
        else
          dot_count += 1 if byte == DOT
          unless in_segment
            in_segment = true
            bracket_segment_count += 1
          end
        end
      end
      return bracket_segment_count if dot_count == 0

      splits_on_dots = bracket_segment_count <= 1 || !(has_open_bracket && has_close_bracket)
      splits_on_dots ? Math.max(bracket_segment_count, dot_count + 1) : bracket_segment_count
    end

    # Returns the index written in *digits*, or nil when it is not a plain
    # decimal number from 0 to `max_array_index`. Overflow yields nil.
    private def parse_index(digits : String) : UInt32?
      return if digits.empty? || digits.bytesize > MAX_DIGITS
      return unless digits.each_byte.all?(&.unsafe_chr.ascii_number?)

      index = digits.to_u32?
      return unless index
      return if index > limits.max_array_index
      index
    end

    private def negative_integer?(segment : String) : Bool
      return false unless segment.bytesize > 1 && segment.starts_with?('-')
      segment.byte_slice(1).each_byte.all?(&.unsafe_chr.ascii_number?)
    end

    private def invalid_index! : NoReturn
      raise Amber::Exceptions::ParameterLimitExceeded.new(
        "Request parameter array indices must be whole numbers from 0 to #{limits.max_array_index} (max_array_index).",
        "max_array_index",
        limits.max_array_index
      )
    end

    private def exceed!(limit_name : String, limit_value : UInt64) : NoReturn
      raise Amber::Exceptions::ParameterLimitExceeded.new(limit_name, limit_value)
    end
  end
end
