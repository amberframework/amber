require "../constraint"
require "../../support/accept_header"

module Amber::Router::Constraints
  # Matches requests whose `Accept` header lists a given media type.
  #
  # With a version, it matches the versioned vendor media type that
  # `api_version "v1", strategy: :media_type` routes on: `Accept.new(
  # "application/vnd.myapp", "v1")` matches `application/vnd.myapp.v1` and
  # `application/vnd.myapp.v1+json`, and not `application/vnd.myapp.v10+json`
  # or `*/*`: a client names the version it wants.
  #
  # Without one, it matches the media type itself and the ranges that cover
  # it: `Accept.new("application/json")` matches `application/json`,
  # `application/*` and `*/*` (what `curl` sends), and not
  # `application/ld+json` or `text/*`.
  #
  # Each comma-separated entry of the header is read on its own, ignoring
  # case, as media types are compared. An entry whose weight is zero
  # (`;q=0`) refuses that type. For each representation the first range
  # at the highest specificity decides. Ordinary checks and up to four
  # matching vendor types use only slices of the header.
  class Accept
    include Amber::Router::Constraint

    # The media type a matching entry names, lowercase:
    # `application/json`, or `application/vnd.myapp.v1` with a version.
    @expected_media_type : String
    # Bytes of the type before the `/` (`application`), for a `type/*` range.
    @expected_type_bytesize : Int32
    @has_a_version : Bool

    def initialize(media_type : String, version : String? = nil)
      @has_a_version = !version.nil?
      expected = version ? "#{media_type}.#{version}" : media_type
      @expected_media_type = expected.downcase
      @expected_type_bytesize = @expected_media_type.byte_index('/'.ord) || @expected_media_type.bytesize
    end

    # Records the dependency on Accept even when the field is missing.
    # Returns true when a matching representation has positive weight.
    def matches?(request : HTTP::Request) : Bool
      request.note_accept_negotiation
      header = request.headers["Accept"]?
      return false unless header
      return versioned_matches?(header) if @has_a_version

      # RFC 9110 section 12.5.1 gives a more specific range precedence,
      # even when its effective weight is zero.
      best = 0_u8
      accepted = false
      each_preference(header) do |_, specificity, allowed|
        if specificity > best
          best = specificity
          accepted = allowed
        end
      end
      accepted
    end

    private def each_preference(header : String, & : Bytes, UInt8, Bool ->) : Nil
      entry_start = 0_u32
      while entry_start < header.bytesize
        entry_end = Amber::Support::AcceptHeader.delimiter_offset(header.to_slice, ','.ord.to_u8, entry_start)
        media_type, rank, allowed = entry_preference(header, entry_start, entry_end)
        yield media_type, rank, allowed if rank > 0
        entry_start = entry_end + 1_u32
      end
    end

    # A versioned route can offer several formats. Keep the first four
    # distinct names inline. Index additional names for this request only,
    # so a long list of suffixes never requires rescanning the header.
    private def versioned_matches?(header : String) : Bool
      offers = StaticArray({Bytes, UInt8, Bool}, 4).new({Bytes.empty, 0_u8, false})
      additional = nil
      each_preference(header) do |media_type, rank, allowed|
        index = 0_u8
        while index < offers.size
          name = offers[index][0]
          break if name.empty? || Amber::Support::AcceptHeader.same_ascii_text?(name, media_type)
          index += 1_u8
        end

        if index < offers.size
          next if rank <= offers[index][1]
          offers[index] = {media_type, rank, allowed}
        else
          by_name = additional ||= Hash(String, {UInt8, Bool}).new({0_u8, false})
          key = String.new(media_type).downcase(:ascii)
          next if rank <= by_name[key][0]
          by_name[key] = {rank, allowed}
        end
      end

      return true if offers.any? { |offer| offer[2] }
      if by_name = additional
        by_name.each_value { |preference| return true if preference[1] }
      end
      false
    end

    # Returns the media type and its preference. Zero denotes an
    # unrelated type. Higher ranks distinguish */*, type/* and
    # the exact media type in increasing order. Slice indices use the
    # signed offsets expected by the existing string scanners.
    private def entry_preference(header : String, first : UInt32, limit : UInt32) : {Bytes, UInt8, Bool}
      entry_start = first.to_i32
      entry_end = limit.to_i32
      semicolon_offset = header.to_slice[entry_start, entry_end - entry_start].index(';'.ord)
      parameters_start = semicolon_offset ? entry_start + semicolon_offset : nil
      range_start, range_end = trimmed(header, entry_start, parameters_start || entry_end)
      return {Bytes.empty, 0_u8, false} unless names_expected_type?(header, range_start, range_end - range_start)
      media_type = header.to_slice[range_start, range_end - range_start]

      specificity = if range_end > range_start && header.byte_at(range_end - 1) == '*'.ord
                      header.byte_at(range_start) == '*'.ord ? 1_u8 : 2_u8
                    else
                      3_u8
                    end
      return {media_type, specificity + 1_u8, true} unless parameters_start

      # These routes offer a bare type. A foreign media parameter ranks
      # below even a wildcard, just as it does in the controller responder.
      bounds = header.to_slice[parameters_start + 1, entry_end - parameters_start - 1]
      quality, parameters = Amber::Support::AcceptHeader.read_parameters(bounds, false)
      rank = parameters.empty? ? specificity + 1_u8 : 1_u8
      allowed = quality > 0 && !refused_by_weight?(header, parameters_start + 1, entry_end)
      {media_type, rank, allowed}
    end

    private def names_expected_type?(header : String, start : Int32, length : Int32) : Bool
      expected = @expected_media_type
      return true if length == expected.bytesize && same_ignoring_case?(header, start, expected, 0, length)

      if @has_a_version
        # A structured syntax suffix: `+json`, `+xml`, never a bare `+`.
        return length > expected.bytesize + 1 &&
          same_ignoring_case?(header, start, expected, 0, expected.bytesize) &&
          header.byte_at(start + expected.bytesize) == '+'.ord
      end

      # `*/*`, or `type/*` for the expected type.
      wildcard_start = start + length - 2
      return false unless length >= 3 && header.byte_at(wildcard_start) == '/'.ord && header.byte_at(wildcard_start + 1) == '*'.ord
      type_length = length - 2
      return true if type_length == 1 && header.byte_at(start) == '*'.ord

      type_length == @expected_type_bytesize && same_ignoring_case?(header, start, expected, 0, type_length)
    end

    # Whether the parameters between *start* and *finish* carry a `q` weight
    # that is missing, refused or inconsistent at thousandths precision.
    private def refused_by_weight?(header : String, start : Int32, finish : Int32) : Bool
      # Zero is available as the initial state because it refuses immediately.
      first_weight = 0_u16
      parameter_start = start
      while parameter_start < finish
        parameter_end = Amber::Support::AcceptHeader.delimiter_offset(header.to_slice[0, finish], ';'.ord.to_u8, parameter_start.to_u32).to_i32
        name_start, name_end = trimmed(header, parameter_start, parameter_end)
        if name_start < name_end && (header.byte_at(name_start) | 0x20_u8) == 'q'.ord
          equals_at = name_start + 1
          # A bare q is a missing weight, even before a later valid q.
          return true if equals_at == name_end
          while equals_at < name_end && blank?(header.byte_at(equals_at))
            equals_at += 1
          end
          if equals_at < name_end && header.byte_at(equals_at) == '='.ord
            value_start, value_end = trimmed(header, equals_at + 1, name_end)
            # A second weight cannot undo a refusal in the same range.
            weight = header.to_slice[value_start, value_end - value_start]
            quality = Amber::Support::AcceptHeader.quality_thousandths(weight).to_u16
            return true if quality == 0
            return true unless first_weight == 0 || first_weight == quality
            first_weight = quality
          end
        end
        parameter_start = parameter_end + 1
      end
      false
    end

    # The bounds of the text between *start* and *finish* without the spaces
    # and tabs around it.
    private def trimmed(header : String, start : Int32, finish : Int32) : {Int32, Int32}
      while start < finish && blank?(header.byte_at(start))
        start += 1
      end
      while finish > start && blank?(header.byte_at(finish - 1))
        finish -= 1
      end
      {start, finish}
    end

    private def blank?(byte : UInt8) : Bool
      byte == ' '.ord || byte == '\t'.ord
    end

    # Compares *length* bytes of *header* from *start* with *expected* (already
    # lowercase) from *expected_start*, ignoring ASCII case.
    private def same_ignoring_case?(header : String, start : Int32, expected : String, expected_start : Int32, length : Int32) : Bool
      length.times do |offset|
        byte = header.byte_at(start + offset)
        byte |= 0x20_u8 if byte >= 'A'.ord && byte <= 'Z'.ord
        return false unless byte == expected.byte_at(expected_start + offset)
      end
      true
    end
  end
end
