require "base64"
require "uri"
require "./error"

module Amber::Mailer
  # Checks and encodes the values written into message headers (RFC 5322).
  #
  # A header value that held a carriage return or a line feed would end its
  # header line and start a new one of the sender's choosing, so every value
  # is checked before it is written, and a value holding one is refused with
  # `InvalidEmailError`.
  module HeaderField
    CRLF = "\r\n"

    # RFC 5322, section 2.1.1: a line is at most 998 characters and should be
    # at most 78, not counting the line break.
    LINE_PREFERRED_LENGTH =  78
    LINE_MAX_LENGTH       = 998

    # The headers `MimeBuilder` writes itself. A custom header with one of
    # these names would give the message two of them.
    NAMES_THE_BUILDER_WRITES = {
      "from", "to", "cc", "bcc", "reply-to", "subject", "date", "sender",
      "mime-version", "content-type", "content-transfer-encoding",
    }

    # RFC 2047, section 2: an encoded word is at most 75 characters long.
    private ENCODED_WORD_PREFIX     = "=?UTF-8?B?"
    private ENCODED_WORD_SUFFIX     = "?="
    private ENCODED_WORD_MAX_LENGTH = 75
    # RFC 2047 section 2 counts the field name and continuation whitespace too.
    private ENCODED_LINE_MAX_LENGTH = 76_u8
    # The bytes of text one encoded word has room for.
    private ENCODED_WORD_TEXT_BYTES = (ENCODED_WORD_MAX_LENGTH - ENCODED_WORD_PREFIX.size - ENCODED_WORD_SUFFIX.size) // 4 * 3

    # RFC 5322, section 2.2: a header name is printable ASCII without ":".
    private HEADER_NAME            = /\A[\x21-\x39\x3B-\x7E]+\z/
    private HEADER_NAME_MAX_LENGTH = 64

    # RFC 2045, section 5.1: `type/subtype`, each a token.
    private MEDIA_TYPE = /\A[A-Za-z0-9!#$&^_.+\-]+\/[A-Za-z0-9!#$&^_.+\-]+\z/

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

    # Raises `InvalidEmailError` unless *name* is a header name an
    # application may add: printable ASCII without ":", at most 64
    # characters, and not one of `NAMES_THE_BUILDER_WRITES`.
    def self.require_custom_header_name(name : String) : String
      unless HEADER_NAME.matches?(name) && name.size <= HEADER_NAME_MAX_LENGTH
        raise InvalidEmailError.new("Header name #{name.inspect} is not a valid header name")
      end
      if NAMES_THE_BUILDER_WRITES.includes?(name.downcase)
        raise InvalidEmailError.new("Header name #{name.inspect} is written by the mailer itself; set it through the email's own field")
      end
      name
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

    # One header line, `Name: value`, for a text value (Subject, a custom
    # header), ending in CRLF.
    #
    # Raises `InvalidEmailError` when the value holds a control character
    # other than HTAB: C0, DEL and the C1 controls U+0080 to U+009F, since
    # some readers take U+0085 (NEL) as a line break.
    #
    # An ASCII value is written as it is and folded at spaces so that lines
    # stay within 78 characters where the words allow it. A value outside
    # ASCII, or one holding a word too long for a line of 998 characters, is
    # written as RFC 2047 encoded words.
    def self.text_line(name : String, value : String, described_as : String) : String
      require_single_line(value, described_as)
      value.each_char do |char|
        if char.control? && char != '\t'
          raise InvalidEmailError.new("#{described_as} holds a control character")
        end
      end
      if value.ascii_only? && value.split(' ').all? { |word| word.size <= LINE_MAX_LENGTH - name.size - 2 }
        return folded_line(name, value.split(' '))
      end
      folded_line(name, list_of_encoded_words(value), encoded: true)
    end

    # One header line, `Name: mailbox, mailbox`, ending in CRLF and folded
    # between mailboxes and between encoded words in display names.
    #
    # Raises `InvalidEmailError` when a written line would exceed
    # `LINE_MAX_LENGTH` (998) characters.
    def self.address_line(name : String, list_of_mailboxes : Array(Mailbox)) : String
      list_of_parts = [] of String
      has_encoded_words = false
      list_of_mailboxes.each_with_index do |mailbox, index|
        part = mailbox.to_header
        part = "#{part}," if index + 1 < list_of_mailboxes.size
        display_name = mailbox.display_name
        if display_name && !display_name.ascii_only?
          # Only generated encoded words have safe spaces inside the phrase.
          has_encoded_words = true
          part.split(' ') { |word| list_of_parts << word }
        else
          list_of_parts << part
        end
      end
      field = folded_line(name, list_of_parts, encoded: has_encoded_words)
      # Check the written form because folding can leave a comma on the
      # preceding line and encoded display names can expand on the wire.
      field.each_line do |line|
        if line.bytesize > LINE_MAX_LENGTH
          raise InvalidEmailError.new("The #{name} header exceeds #{LINE_MAX_LENGTH} characters on one line")
        end
      end
      field
    end

    # A display name as RFC 5322 writes it before `<address>`: plain words as
    # they are, other ASCII text as a quoted string, and text outside ASCII
    # as encoded words.
    def self.phrase(display_name : String) : String
      return display_name if Mailbox.plain_phrase?(display_name)
      return list_of_encoded_words(display_name).join(' ') unless display_name.ascii_only?
      %("#{display_name.gsub('\\', "\\\\").gsub('"', "\\\"")}")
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

    # Folds at a space, including the one after the colon when an encoded
    # word would otherwise overrun the first physical line.
    private def self.folded_line(name : String, list_of_parts : Array(String), *, encoded : Bool = false) : String
      String.build do |io|
        io << name << ':'
        limit = encoded ? ENCODED_LINE_MAX_LENGTH : LINE_PREFERRED_LENGTH.to_u8
        line_length = name.bytesize.to_u32 + 1_u32
        list_of_parts.each_with_index do |part, index|
          width = part.bytesize.to_u32 + 1_u32
          if (encoded || index > 0) && line_length + width > limit
            io << CRLF
            line_length = 0_u32
          end
          io << ' ' << part
          line_length += width
        end
        io << CRLF
      end
    end

    # RFC 2047 "B" encoded words, each at most 75 characters and each holding
    # whole characters.
    private def self.list_of_encoded_words(text : String) : Array(String)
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
      list_of_words
    end

    private def self.encoded_word(bytes : Bytes) : String
      "#{ENCODED_WORD_PREFIX}#{Base64.strict_encode(bytes)}#{ENCODED_WORD_SUFFIX}"
    end
  end
end
