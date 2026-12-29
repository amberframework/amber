require "../support/control_characters"
require "./error"
require "./header_field"

module Amber::Mailer
  # One mailbox: an address, with an optional display name (RFC 5322,
  # section 3.4).
  #
  # Every address an `Email` holds is parsed into exactly one `Mailbox`, and
  # both the message headers and the SMTP envelope are written from the parsed
  # value. A string therefore names one recipient or is refused: a comma, a
  # semicolon, a group, a second angle-bracket address or a line break cannot
  # add a recipient to a header or to the envelope.
  #
  # Accepted forms:
  #
  # ```text
  # alice@example.com
  # <alice@example.com>
  # Alice Smith <alice@example.com>
  # "Smith, Alice" <alice@example.com>
  # ```
  #
  # The address is `local-part@domain` in ASCII: the local part is atoms
  # joined by single dots, and the domain is host name labels joined by dots
  # or an address literal in square brackets. Quoted local parts and
  # addresses outside ASCII are refused.
  struct Mailbox
    getter display_name : String?
    getter address : String

    # RFC 5321, section 4.5.3.1.
    LOCAL_PART_MAX_BYTES =  64
    DOMAIN_MAX_BYTES     = 255
    ADDRESS_MAX_BYTES    = 254
    # RFC 1035, section 2.3.4.
    DOMAIN_LABEL_MAX_BYTES = 63

    private ATOM_TEXT    = "[A-Za-z0-9!#$%&'*+/=?^_`{|}~\\-]+"
    private LOCAL_PART   = /\A#{ATOM_TEXT}(?:\.#{ATOM_TEXT})*\z/
    private DOMAIN_LABEL = "[A-Za-z0-9](?:[A-Za-z0-9\\-]{0,61}[A-Za-z0-9])?"
    private DOMAIN       = /\A(?:#{DOMAIN_LABEL}(?:\.#{DOMAIN_LABEL})*|\[[A-Za-z0-9:.\-]+\])\z/
    # A display name that can be written without quotes: atoms and spaces.
    private PLAIN_PHRASE = /\A[A-Za-z0-9!#$%&'*+\/=?^_`{|}~\- ]+\z/

    def initialize(@address : String, @display_name : String? = nil)
    end

    # Parses *value* as exactly one mailbox.
    #
    # Raises `InvalidEmailError`, naming the field as *described_as*, when
    # *value* is anything else.
    def self.parse(value : String, described_as : String) : Mailbox
      value.each_char do |char|
        if char == '\r' || char == '\n' || char == '\0'
          raise InvalidEmailError.new("#{described_as} holds a line break or a NUL character")
        end
      end

      text = value.strip
      raise InvalidEmailError.new("#{described_as} holds no address") if text.empty?

      unless text.ends_with?('>')
        return new(require_address(text, described_as))
      end

      opening_bracket = text.rindex('<')
      unless opening_bracket
        raise InvalidEmailError.new("#{described_as} is not one address")
      end
      address = require_address(text[(opening_bracket + 1)..-2], described_as)
      display_name = require_display_name(text[0, opening_bracket].strip, described_as)
      new(address, display_name.empty? ? nil : display_name)
    end

    # The mailbox as it is written in a From, To, Cc or Reply-To header: the
    # address alone, or the display name and the address in angle brackets.
    # A display name is written as it is when it is plain words, as a quoted
    # string when it holds other ASCII characters, and as RFC 2047 encoded
    # words when it holds characters outside ASCII.
    def to_header : String
      name = display_name
      return address unless name
      "#{HeaderField.phrase(name)} <#{address}>"
    end

    # The mailbox for `MAIL FROM:<...>` and `RCPT TO:<...>`.
    def to_envelope : String
      address
    end

    private def self.require_address(text : String, described_as : String) : String
      separator = text.rindex('@')
      unless separator
        raise InvalidEmailError.new("#{described_as} is not one address of the form name@domain")
      end
      local_part = text[0, separator]
      domain = text[(separator + 1)..]

      # The sizes are checked first, each with its own message, so an address
      # that is only too long is not called malformed. A 254-byte address
      # leaves at most 252 bytes for the domain, so DOMAIN_MAX_BYTES never
      # decides here; HeaderField checks it for a HELO name.
      if text.bytesize > ADDRESS_MAX_BYTES
        raise InvalidEmailError.new("#{described_as} is #{text.bytesize} bytes; an address is at most #{ADDRESS_MAX_BYTES} bytes (RFC 5321 section 4.5.3.1.3)")
      end
      if local_part.bytesize > LOCAL_PART_MAX_BYTES
        raise InvalidEmailError.new("#{described_as} has a #{local_part.bytesize}-byte local part; a local part is at most #{LOCAL_PART_MAX_BYTES} bytes (RFC 5321 section 4.5.3.1.1)")
      end
      unless domain.starts_with?('[')
        domain.split('.') do |label|
          if label.bytesize > DOMAIN_LABEL_MAX_BYTES
            raise InvalidEmailError.new("#{described_as} has a #{label.bytesize}-byte domain label; a label is at most #{DOMAIN_LABEL_MAX_BYTES} bytes (RFC 1035 section 2.3.4)")
          end
        end
      end

      is_well_formed = text.ascii_only? &&
                       LOCAL_PART.matches?(local_part) &&
                       DOMAIN.matches?(domain)
      unless is_well_formed
        raise InvalidEmailError.new("#{described_as} is not one address of the form name@domain")
      end
      text
    end

    # The display name as plain text: surrounding quotes removed and
    # backslash escapes undone. An angle bracket, or a quote that is not part
    # of one surrounding pair, makes the value something other than one
    # mailbox, and so does text that is not valid UTF-8.
    private def self.require_display_name(text : String, described_as : String) : String
      # Asked before unquoting, which would write a replacement character in
      # place of a bad byte.
      raise InvalidEmailError.new("#{described_as} is not one address") unless text.valid_encoding?
      HeaderField.require_no_direction_character(text, described_as)

      if text.size >= 2 && text.starts_with?('"') && text.ends_with?('"')
        inner = text[1..-2]
        unquoted = String.build do |io|
          is_escaped = false
          inner.each_char do |char|
            if is_escaped
              io << char
              is_escaped = false
            elsif char == '\\'
              is_escaped = true
            elsif char == '"'
              raise InvalidEmailError.new("#{described_as} is not one address")
            else
              io << char
            end
          end
          raise InvalidEmailError.new("#{described_as} is not one address") if is_escaped
        end
        return unquoted
      end

      text.each_char do |char|
        if char == '<' || char == '>' || char == '"' || char == ',' || char == ';' || char == ':' || char == '@' || Support::ControlCharacters.control_character?(char)
          raise InvalidEmailError.new("#{described_as} is not one address; write a display name that holds punctuation in double quotes")
        end
      end
      text
    end

    # :nodoc:
    # The regex matches ASCII only and raises on text that is not valid
    # UTF-8, so text outside ASCII is answered before it.
    def self.plain_phrase?(text : String) : Bool
      text.ascii_only? && PLAIN_PHRASE.matches?(text)
    end
  end
end
