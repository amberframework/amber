module Amber::Support
  # :nodoc:
  # Reads list-based HTTP field values as RFC 9110 §5.6 defines them, in
  # place and without allocating:
  #
  # * §5.6.1: a list is split on commas outside quoted strings; empty
  #   elements and the optional whitespace (SP, HTAB) around each element
  #   are skipped.
  # * §5.6.2: a token is one or more `tchar` bytes.
  # * §5.6.4: a quoted string runs from `"` to the next `"` not escaped by
  #   a quoted pair (`\` and the byte after it).
  # * §5.6.6: parameters follow an element's first `;`.
  #
  # ```
  # Amber::Support::FieldList.each_element(%(gzip;q="1,2", chunked)) { |element| String.new(element) }
  # # yields `gzip;q="1,2"`, then `chunked`, and returns true
  # ```
  module FieldList
    # How the parameters after an element's first `;` are read.
    enum ParameterGrammar : UInt8
      # RFC 9110 §5.6.6: `*( OWS ";" OWS [ name "=" value ] )`. Empty
      # parameters are allowed; no whitespace is allowed around `=`.
      Shared
      # RFC 9112 §7 `transfer-parameter`: every parameter is
      # `name BWS "=" BWS value`, so empty parameters are refused and
      # whitespace around `=` is allowed.
      TransferCoding
    end

    private DOUBLE_QUOTE = '"'.ord.to_u8
    private BACKSLASH    = '\\'.ord.to_u8
    private COMMA        = ','.ord.to_u8
    private SEMICOLON    = ';'.ord.to_u8
    private EQUALS       = '='.ord.to_u8
    private SPACE        = ' '.ord.to_u8
    private HTAB         = '\t'.ord.to_u8

    # Yields each nonempty element of the list *value* without the SP and
    # HTAB around it, as a view into *value*. A comma inside a quoted string
    # does not end an element. Returns `false` when *value* ends inside a
    # quoted string (the list is malformed; the elements before the
    # unterminated one were already yielded), `true` otherwise.
    # collar: none, module function; field_list_spec.cr ".each_element" and response_transfer_coding_spec.cr (through SlotResponse) drive it
    def self.each_element(value : String, & : Bytes ->) : Bool
      bytes = value.to_slice
      start = 0_u32
      size = bytes.size.to_u32
      while start <= size
        stop = unquoted_offset(bytes, COMMA, start)
        return false unless stop
        element = trimmed(bytes[start, stop - start])
        yield element unless element.empty?
        start = stop + 1_u32
      end
      true
    end

    # Splits *element* at its first `;` outside a quoted string: the part
    # before it without trailing SP and HTAB (an element's name, such as a
    # coding name), and the parameters from that `;` on (empty when the
    # element has no `;`).
    # collar: none, module function; field_list_spec.cr ".name_and_parameters" and response_transfer_coding_spec.cr drive it
    def self.name_and_parameters(element : Bytes) : Tuple(Bytes, Bytes)
      stop = unquoted_offset(element, SEMICOLON, 0_u32) || element.size.to_u32
      {trimmed(element[0, stop]), element[stop, element.size.to_u32 - stop]}
    end

    # Whether *parameters* (empty, or the text from an element's first `;`
    # on, as `name_and_parameters` returns it) is well formed under
    # *grammar*, which each caller names for the RFC its field follows: each parameter is a token name, `=`, and a token or a
    # complete quoted string as the value.
    # collar: none, module function; field_list_spec.cr ".valid_parameters?" covers both grammars and response_transfer_coding_spec.cr the transfer one
    def self.valid_parameters?(parameters : Bytes, grammar : ParameterGrammar) : Bool
      return true if parameters.empty?
      return false unless parameters[0] == SEMICOLON
      start = 1_u32
      size = parameters.size.to_u32
      while start <= size
        stop = unquoted_offset(parameters, SEMICOLON, start)
        return false unless stop
        parameter = trimmed(parameters[start, stop - start])
        if parameter.empty?
          return false if grammar.transfer_coding?
        else
          return false unless valid_parameter?(parameter, grammar)
        end
        start = stop + 1_u32
      end
      true
    end

    # Whether *bytes* is a token (RFC 9110 §5.6.2): one or more `tchar`.
    # collar: none, module function; field_list_spec.cr ".token?" checks every byte 0x00-0xFF
    def self.token?(bytes : Bytes) : Bool
      return false if bytes.empty?
      bytes.all? { |byte| tchar?(byte) }
    end

    # Whether *byte* is a `tchar`: an ASCII letter or digit, or one of
    # ``!#$%&'*+-.^_`|~``.
    # collar: none, module function; field_list_spec.cr ".token?" checks it on every byte 0x00-0xFF
    def self.tchar?(byte : UInt8) : Bool
      return true if 'a'.ord <= byte <= 'z'.ord || 'A'.ord <= byte <= 'Z'.ord || '0'.ord <= byte <= '9'.ord
      case byte
      when '!'.ord, '#'.ord, '$'.ord, '%'.ord, '&'.ord, '\''.ord, '*'.ord, '+'.ord,
           '-'.ord, '.'.ord, '^'.ord, '_'.ord, '`'.ord, '|'.ord, '~'.ord
        true
      else
        false
      end
    end

    # Whether *bytes* and *word* hold the same text in any ASCII letter
    # case, as token names such as coding and field names compare.
    # collar: none, module function; field_list_spec.cr ".same_token?" and the case rows of response_transfer_coding_spec.cr
    def self.same_token?(bytes : Bytes, word : String) : Bool
      return false unless bytes.size == word.bytesize
      bytes.each_with_index do |byte, index|
        return false unless ascii_lowercase(byte) == ascii_lowercase(word.to_unsafe[index])
      end
      true
    end

    # Whether an element of the list *value*, whole, is *word* in any ASCII
    # letter case, as a `Connection` option or the `trailers` element of
    # `TE` is found. An element with parameters (`x;a=1`) is not *word*,
    # and a list with an unterminated quoted string lists nothing.
    # collar: none, module function; field_list_spec.cr ".lists?" and the HTTP/2 Connection and TE rows drive it
    def self.lists?(value : String, word : String) : Bool
      found = false
      is_well_formed = each_element(value) do |element|
        found = true if same_token?(element, word)
      end
      found && is_well_formed
    end

    # Whether *bytes* is one complete quoted string (RFC 9110 §5.6.4):
    # `"`, then `qdtext` or quoted pairs, then the closing `"` as the last
    # byte.
    # collar: none, module function; field_list_spec.cr ".quoted_string?" and the parameter rows of ".valid_parameters?"
    def self.quoted_string?(bytes : Bytes) : Bool
      return false unless bytes.size >= 2 && bytes[0] == DOUBLE_QUOTE
      index = 1_u32
      last = bytes.size.to_u32 - 1_u32
      while index < last
        byte = bytes[index]
        if byte == BACKSLASH
          index += 1_u32
          return false unless index < last && quoted_pair_byte?(bytes[index])
        elsif byte == DOUBLE_QUOTE || !qdtext?(byte)
          return false
        end
        index += 1_u32
      end
      index == last && bytes[last] == DOUBLE_QUOTE
    end

    # The text the quoted string *quoted* carries: the bytes between its
    # quotes, each quoted pair read as the byte after its backslash
    # (RFC 9110 §5.6.4). *quoted* must be one complete quoted string
    # (see `quoted_string?`).
    # collar: none, module function; field_list_spec.cr ".quoted_string_text" and the Forwarded rows of client_address_spec.cr drive it
    def self.quoted_string_text(quoted : Bytes) : String
      inner = quoted[1, quoted.size - 2]
      return String.new(inner) unless inner.includes?(BACKSLASH)
      String.build(inner.size) do |text|
        is_escaped = false
        inner.each do |byte|
          if !is_escaped && byte == BACKSLASH
            is_escaped = true
          else
            text.write_byte(byte)
            is_escaped = false
          end
        end
      end
    end

    # One `name=value` parameter, already trimmed and nonempty.
    # collar: none, private; reached through valid_parameters? (field_list_spec.cr ".valid_parameters?")
    private def self.valid_parameter?(parameter : Bytes, grammar : ParameterGrammar) : Bool
      equals = parameter.index(EQUALS) || return false
      name = parameter[0, equals]
      value = parameter[equals + 1, parameter.size - equals - 1]
      if grammar.transfer_coding?
        name = trimmed(name)
        value = trimmed(value)
      end
      return false unless token?(name)
      token?(value) || quoted_string?(value)
    end

    # The offset of the first *delimiter* at or after *start* that is not
    # inside a quoted string, or the size of *bytes* when there is none;
    # `nil` when *bytes* ends inside a quoted string.
    # collar: none, private; reached through each_element, name_and_parameters and valid_parameters? (field_list_spec.cr)
    private def self.unquoted_offset(bytes : Bytes, delimiter : UInt8, start : UInt32) : UInt32?
      quoted = false
      index = start
      size = bytes.size.to_u32
      while index < size
        byte = bytes[index]
        if quoted
          if byte == BACKSLASH
            index += 1_u32
            return nil unless index < size
          elsif byte == DOUBLE_QUOTE
            quoted = false
          end
        elsif byte == DOUBLE_QUOTE
          quoted = true
        elsif byte == delimiter
          return index
        end
        index += 1_u32
      end
      quoted ? nil : size
    end

    # *bytes* without leading and trailing SP and HTAB (OWS).
    # collar: none, private; reached through each_element and name_and_parameters (field_list_spec.cr OWS rows)
    private def self.trimmed(bytes : Bytes) : Bytes
      first = 0_u32
      last = bytes.size.to_u32
      while first < last && blank?(bytes[first])
        first += 1_u32
      end
      while last > first && blank?(bytes[last - 1_u32])
        last -= 1_u32
      end
      bytes[first, last - first]
    end

    # collar: none, private; reached through same_token? (field_list_spec.cr ".same_token?")
    private def self.ascii_lowercase(byte : UInt8) : UInt8
      'A'.ord <= byte <= 'Z'.ord ? byte + 32_u8 : byte
    end

    # collar: none, private; reached through trimmed (field_list_spec.cr OWS rows)
    private def self.blank?(byte : UInt8) : Bool
      byte == SPACE || byte == HTAB
    end

    # `qdtext`: HTAB, SP, `!`, `#`-`[`, `]`-`~`, or obs-text (0x80-0xFF).
    # collar: none, private; reached through quoted_string? (field_list_spec.cr control-byte rows)
    private def self.qdtext?(byte : UInt8) : Bool
      byte == HTAB || byte == SPACE || byte == 0x21_u8 || (0x23_u8 <= byte <= 0x5B_u8) ||
        (0x5D_u8 <= byte <= 0x7E_u8) || byte >= 0x80_u8
    end

    # The byte after `\` in a quoted pair: HTAB, SP, VCHAR or obs-text.
    # collar: none, private; reached through quoted_string? (field_list_spec.cr escaped-byte rows)
    private def self.quoted_pair_byte?(byte : UInt8) : Bool
      byte == HTAB || byte == SPACE || (0x21_u8 <= byte <= 0x7E_u8) || byte >= 0x80_u8
    end
  end
end
