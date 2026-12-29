require "base64"
require "uri"
require "../support/control_characters"
require "./error"
require "./utf8_text"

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

    # RFC 2045, section 5.1: `type/subtype`, each a token of printable
    # US-ASCII other than the tspecials `()<>@,;:\"/[]?=`.
    private MEDIA_TYPE = /\A[!#$%&'*+\-.0-9A-Z^_`a-z{|}~]+\/[!#$%&'*+\-.0-9A-Z^_`a-z{|}~]+\z/

    # RFC 5322, section 3.6.4: `msg-id` without its optional comments and
    # folding whitespace, `"<" id-left "@" id-right ">"`. id-left is a
    # dot-atom-text; id-right is a dot-atom-text or a no-fold-literal,
    # `"[" *dtext "]"`. atext and dtext are from sections 3.2.3 and 3.4.1.
    private MESSAGE_ID = %r{\A<[A-Za-z0-9!#$%&'*+\-/=?^_`{|}~]+(?:\.[A-Za-z0-9!#$%&'*+\-/=?^_`{|}~]+)*@(?:[A-Za-z0-9!#$%&'*+\-/=?^_`{|}~]+(?:\.[A-Za-z0-9!#$%&'*+\-/=?^_`{|}~]+)*|\[[\x21-\x5A\x5E-\x7E]*\])>\z}

    # RFC 5321, section 4.1.2: a domain, or an address literal in brackets.
    private HELO_DOMAIN = /\A(?:[A-Za-z0-9](?:[A-Za-z0-9\-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9\-]{0,61}[A-Za-z0-9])?)*|\[[A-Za-z0-9:.\-]+\])\z/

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
    # characters, and not one of `NAMES_THE_BUILDER_WRITES`. A name that is
    # not valid UTF-8 is refused too.
    def self.require_custom_header_name(name : String) : String
      # The regexes here raise `ArgumentError` on text that is not valid
      # UTF-8. Each of them matches ASCII only, so each check asks that first.
      unless name.ascii_only? && HEADER_NAME.matches?(name) && name.size <= HEADER_NAME_MAX_LENGTH
        raise InvalidEmailError.new("Header name #{name.inspect} is not a valid header name")
      end
      if NAMES_THE_BUILDER_WRITES.includes?(name.downcase)
        raise InvalidEmailError.new("Header name #{name.inspect} is written by the mailer itself; set it through the email's own field")
      end
      name
    end

    # Raises `InvalidEmailError` unless *media_type* is `type/subtype` with
    # each part an RFC 2045 section 5.1 token. Text that is not valid UTF-8
    # is refused the same way.
    def self.require_media_type(media_type : String) : String
      return media_type if media_type.ascii_only? && MEDIA_TYPE.matches?(media_type)
      raise InvalidEmailError.new("Attachment media type #{media_type.inspect} is not a valid media type")
    end

    # Raises `InvalidEmailError` unless *value*, the value of a header named
    # *name*, is one RFC 5322 section 3.6.4 `msg-id` (`<id-left@id-right>`,
    # with no comments or folding whitespace) that fits on one header line:
    # a msg-id holds no space to fold at, so `name: value` must be at most
    # `LINE_MAX_LENGTH` (998) characters. The shortest is `<a@b>`. Text that
    # is not ASCII, invalid UTF-8 included, is refused with the msg-id message.
    def self.require_message_id(name : String, value : String) : String
      # A msg-id is ASCII only; checking that first also keeps text that is
      # not valid UTF-8 away from the regex, which raises on it.
      unless value.ascii_only? && MESSAGE_ID.matches?(value)
        raise InvalidEmailError.new("Message-ID #{value.inspect} is not one <id-left@id-right> msg-id (RFC 5322 section 3.6.4)")
      end
      longest = LINE_MAX_LENGTH - name.bytesize - 2
      if value.bytesize > longest
        raise InvalidEmailError.new("Message-ID exceeds the #{longest} characters that fit on one #{LINE_MAX_LENGTH}-character header line")
      end
      value
    end

    # Raises `InvalidEmailError` unless *domain* can follow `EHLO`. Text that
    # is not valid UTF-8 is refused the same way.
    def self.require_helo_domain(domain : String) : String
      return domain if domain.ascii_only? && domain.bytesize <= Mailbox::DOMAIN_MAX_BYTES && HELO_DOMAIN.matches?(domain)
      raise InvalidEmailError.new("HELO domain #{domain.inspect} is not a domain name or an address literal")
    end

    # Raises `InvalidEmailError` when *value* holds one of the nine characters
    # that set the reading direction of the text around them: U+202A to U+202E
    # and U+2066 to U+2069. With them a name can look like another one.
    def self.require_no_direction_character(value : String, described_as : String) : String
      value.each_char do |char|
        if ('\u{202A}'..'\u{202E}').includes?(char) || ('\u{2066}'..'\u{2069}').includes?(char)
          raise InvalidEmailError.new("#{described_as} holds U+#{char.ord.to_s(16, upcase: true)}, which sets the reading direction")
        end
      end
      value
    end

    # One header line, `Name: value`, for a text value (Subject, a custom
    # header), ending in CRLF.
    #
    # Raises `InvalidEmailError` when the value is not valid UTF-8, holds a
    # character that sets the reading direction, or holds a control character
    # other than HTAB: C0, DEL and the C1 controls U+0080 to U+009F, since some
    # readers take U+0085 (NEL) as a line break.
    #
    # An ASCII value is written as it is and folded at spaces so that lines
    # stay within 78 characters where the words allow it. A value outside
    # ASCII, or one holding a word too long for a line of 998 characters, is
    # written as RFC 2047 encoded words, folded so that every line holding
    # one stays within 76 characters, the field name, the colon and the
    # folding space included (RFC 2047, section 2).
    def self.text_line(name : String, value : String, described_as : String) : String
      Utf8Text.require(value, described_as)
      require_single_line(value, described_as)
      require_no_direction_character(value, described_as)
      value.each_char do |char|
        if char != '\t' && Support::ControlCharacters.control_character?(char)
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
    # as encoded words. Raises `InvalidEmailError` when the name is not valid
    # UTF-8.
    def self.phrase(display_name : String) : String
      Utf8Text.require(display_name, "A display name")
      return display_name if Mailbox.plain_phrase?(display_name)
      return list_of_encoded_words(display_name).join(' ') unless display_name.ascii_only?
      %("#{display_name.gsub('\\', "\\\\").gsub('"', "\\\"")}")
    end

    private DISPOSITION_PREFIX = "Content-Disposition: attachment; "
    private FILE_NAME_TOO_LONG = "Attachment file name exceeds the 998-character Content-Disposition line limit"

    # Formats *file_name* as a quoted parameter or an RFC 2231 UTF-8 value.
    # Raises `InvalidEmailError` for a name that is empty, not valid UTF-8 or
    # holds a character that sets the reading direction, and for one that needs
    # parameter continuations to fit the RFC 5322 section 2.1.1 line limit.
    def self.file_name_parameter(parameter : String, file_name : String) : String
      Utf8Text.require(file_name, "Attachment file name")
      require_single_line(file_name, "Attachment file name")
      require_no_direction_character(file_name, "Attachment file name")
      raise InvalidEmailError.new("Attachment file name must not be empty") if file_name.empty?

      # Bound the input before escaping can expand it. Count the final wire
      # representation because a quote or a UTF-8 byte can take several bytes.
      raise InvalidEmailError.new(FILE_NAME_TOO_LONG) if file_name.bytesize > LINE_MAX_LENGTH
      formatted = if file_name.ascii_only? && file_name.each_char.none?(&.control?)
                    escaped = file_name.gsub('\\', "\\\\").gsub('"', "\\\"")
                    %(#{parameter}="#{escaped}")
                  else
                    "#{parameter}*=UTF-8''#{URI.encode_path_segment(file_name)}"
                  end
      if parameter == "filename" && formatted.bytesize > LINE_MAX_LENGTH - DISPOSITION_PREFIX.bytesize
        raise InvalidEmailError.new(FILE_NAME_TOO_LONG)
      end
      formatted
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
