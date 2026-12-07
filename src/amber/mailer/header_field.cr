require "base64"
require "uri"

module Amber::Mailer
  # Raised when an email cannot be written as a well-formed message: a header
  # name or value, an address, or an attachment's file name or media type
  # holds a character that would end the header line it is written on.
  class InvalidEmailError < Exception
  end

  # Checks and encodes the values written into message headers (RFC 5322) and
  # into the SMTP envelope (RFC 5321).
  #
  # A header value that held a carriage return or a line feed would end its
  # header line and start a new one of the sender's choosing, so every value
  # is checked before it is written, and a value holding one is refused with
  # `InvalidEmailError`.
  module HeaderField
    CRLF = "\r\n"

    # RFC 2047, section 2: an encoded word is at most 75 characters long.
    private ENCODED_WORD_PREFIX     = "=?UTF-8?B?"
    private ENCODED_WORD_SUFFIX     = "?="
    private ENCODED_WORD_MAX_LENGTH = 75
    # Base64 characters one encoded word has room for, and the bytes of text
    # they hold.
    private ENCODED_WORD_TEXT_BYTES = (ENCODED_WORD_MAX_LENGTH - ENCODED_WORD_PREFIX.size - ENCODED_WORD_SUFFIX.size) // 4 * 3

    # RFC 5322, section 2.2: a header name is printable ASCII without ":".
    private HEADER_NAME = /\A[\x21-\x39\x3B-\x7E]+\z/

    # RFC 2045, section 5.1: `type/subtype`, each a token.
    private MEDIA_TYPE = /\A[A-Za-z0-9!#$&^_.+\-]+\/[A-Za-z0-9!#$&^_.+\-]+\z/

    # `display name <address>`.
    private NAME_AND_ADDRESS = /\A(.*)<([^<>]*)>\s*\z/m

    # RFC 5321, section 4.1.2: a domain, or an address literal in brackets.
    private HELO_DOMAIN = /\A(?:[A-Za-z0-9](?:[A-Za-z0-9\-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9\-]*[A-Za-z0-9])?)*|\[[A-Za-z0-9:.\-]+\])\z/

    # Raises `InvalidEmailError` unless *value* can sit on one header line.
    def self.require_single_line(value : String, described_as : String) : String
      value.each_char do |char|
        if char == '\r' || char == '\n' || char == '\0'
          raise InvalidEmailError.new("#{described_as} holds a line break or a NUL character")
        end
      end
      value
    end

    # Raises `InvalidEmailError` unless *name* is a header name.
    def self.require_header_name(name : String) : String
      return name if HEADER_NAME.matches?(name)
      raise InvalidEmailError.new("Header name #{name.inspect} is not a valid header name")
    end

    # Raises `InvalidEmailError` unless *media_type* is `type/subtype`.
    def self.require_media_type(media_type : String) : String
      return media_type if MEDIA_TYPE.matches?(media_type)
      raise InvalidEmailError.new("Attachment media type #{media_type.inspect} is not a valid media type")
    end

    # Raises `InvalidEmailError` unless *domain* can follow `EHLO`.
    def self.require_helo_domain(domain : String) : String
      return domain if HELO_DOMAIN.matches?(domain)
      raise InvalidEmailError.new("HELO domain #{domain.inspect} is not a domain name or an address literal")
    end

    # A text header value (Subject, a custom header): written as it is when
    # it is ASCII, and as RFC 2047 encoded words when it is not.
    def self.encode_text(value : String, described_as : String) : String
      require_single_line(value, described_as)
      return value if value.ascii_only?
      encoded_words(value)
    end

    # An address header value (From, To, Cc, Reply-To). In
    # `display name <address>` a display name outside ASCII is written as
    # RFC 2047 encoded words; the address is written as it is.
    def self.encode_address(value : String, described_as : String) : String
      require_single_line(value, described_as)
      envelope_address(value, described_as)
      return value if value.ascii_only?

      name_and_address = NAME_AND_ADDRESS.match(value)
      return value unless name_and_address

      display_name = name_and_address[1].strip
      return value if display_name.ascii_only?
      "#{encoded_words(display_name.strip('"'))} <#{name_and_address[2]}>"
    end

    # The address SMTP is given in `MAIL FROM:<...>` and `RCPT TO:<...>`: the
    # part between angle brackets of `display name <address>`, or the whole
    # value when it has no angle brackets.
    #
    # Raises `InvalidEmailError` when the address is empty or holds a space,
    # a control character, or an angle bracket, each of which would end the
    # address or the command line it is written on.
    def self.envelope_address(value : String, described_as : String) : String
      name_and_address = NAME_AND_ADDRESS.match(value)
      address = name_and_address ? name_and_address[2] : value.strip

      if address.empty?
        raise InvalidEmailError.new("#{described_as} holds no address")
      end
      address.each_char do |char|
        if char.control? || char.whitespace? || char == '<' || char == '>'
          raise InvalidEmailError.new("#{described_as} holds a character that an address cannot hold")
        end
      end
      address
    end

    # A file name as the value of a `name` or `filename` parameter:
    # `name="report.pdf"` for ASCII, and the RFC 2231 form
    # `name*=UTF-8''r%C3%A9sum%C3%A9.pdf` otherwise.
    def self.file_name_parameter(parameter : String, file_name : String) : String
      require_single_line(file_name, "Attachment file name")
      if file_name.ascii_only? && file_name.each_char.none?(&.control?)
        escaped = file_name.gsub('\\', "\\\\").gsub('"', "\\\"")
        return %(#{parameter}="#{escaped}")
      end
      "#{parameter}*=UTF-8''#{URI.encode_path_segment(file_name)}"
    end

    # RFC 2047 "B" encoded words, each at most 75 characters and each holding
    # whole characters, joined by a folded line break.
    private def self.encoded_words(text : String) : String
      list_of_words = [] of String
      chunk = IO::Memory.new
      text.each_char do |char|
        if chunk.bytesize + char.bytesize > ENCODED_WORD_TEXT_BYTES
          list_of_words << encoded_word(chunk.to_slice)
          chunk = IO::Memory.new
        end
        chunk << char
      end
      list_of_words << encoded_word(chunk.to_slice) unless chunk.empty?
      list_of_words.join("#{CRLF} ")
    end

    private def self.encoded_word(bytes : Bytes) : String
      "#{ENCODED_WORD_PREFIX}#{Base64.strict_encode(bytes)}#{ENCODED_WORD_SUFFIX}"
    end
  end
end
