require "base64"
require "random/secure"
require "./header_field"
require "./quoted_printable"
require "./utf8_text"

module Amber::Mailer
  # Builds RFC 2045-compliant MIME messages from Email structs.
  #
  # Handles the generation of multipart email messages including:
  # - Single-part text or HTML messages
  # - Multipart/alternative messages with both text and HTML
  # - Multipart/mixed messages with file attachments
  # - Base64 encoding of binary attachments
  # - Proper MIME boundary generation using secure random values
  #
  # This module is used internally by `Email#to_mime` and should not
  # typically be called directly.
  module MimeBuilder
    CRLF = "\r\n"

    # Builds a complete MIME message string from an Email struct.
    #
    # The generated message includes all required headers (From, To, Subject,
    # MIME-Version, Date, Message-ID) and custom headers, then the message body
    # in the appropriate MIME structure.
    #
    # Text and HTML bodies are written as quoted-printable, with every line
    # break as CRLF. Header values outside ASCII are written as RFC 2047
    # encoded words.
    #
    # Raises `InvalidEmailError` when an address is not exactly one mailbox,
    # when an address header line would exceed 998 characters, when the
    # subject, a custom header, or an attachment's file name or media type
    # holds a carriage return, a line feed or a NUL character, when an
    # attachment's file name is empty, when an attachment's Content-Type or
    # Content-Disposition line, file name included, would exceed 998
    # characters, when the subject or a custom header value holds any other
    # control character than HTAB, when a custom header's name is not a
    # header name an application may add, or when the email holds a second
    # or blank Message-ID, or a Message-ID that is not one RFC 5322 section
    # 3.6.4 msg-id on one line. Raises it too when the subject, a custom
    # header value, a body or an attachment's file name is not valid UTF-8.
    def self.build(email : Email) : String
      String.build do |io|
        # The Content-Type and Content-Transfer-Encoding headers the body
        # writers add belong to this header block, so each body writer ends
        # the block itself with the blank line.
        write_headers(io, email)
        require_utf8_bodies(email)

        if email.attachments.empty?
          write_body_without_attachments(io, email)
        else
          write_body_with_attachments(io, email)
        end
      end
    end

    # Writes standard and custom email headers to the IO.
    private def self.write_headers(io : IO, email : Email) : Nil
      io << "MIME-Version: 1.0" << CRLF
      io << "Date: " << Time.utc.to_rfc2822 << CRLF
      sender = email.sender_mailbox
      has_message_id = false
      email.headers.each do |name, value|
        if name.downcase == "message-id"
          raise InvalidEmailError.new("An email can hold only one Message-ID") if has_message_id
          raise InvalidEmailError.new("Message-ID must not be blank") if value.blank?
          HeaderField.require_message_id(name, value)
          has_message_id = true
        end
      end
      # RFC 5322 section 3.6.4 gives each generated message its own ID.
      unless has_message_id
        domain = sender.address.split('@').last
        io << "Message-ID: <" << Random::Secure.hex(16_u8) << '@' << domain << '>' << CRLF
      end
      io << HeaderField.address_line("From", [sender])
      io << HeaderField.address_line("To", email.list_of_to_mailboxes)
      io << HeaderField.text_line("Subject", email.subject, "The subject")

      list_of_cc_mailboxes = email.list_of_cc_mailboxes
      unless list_of_cc_mailboxes.empty?
        io << HeaderField.address_line("Cc", list_of_cc_mailboxes)
      end

      if reply_to_mailbox = email.reply_to_mailbox
        io << HeaderField.address_line("Reply-To", [reply_to_mailbox])
      end

      email.headers.each do |name, value|
        io << HeaderField.text_line(HeaderField.require_custom_header_name(name), value, "The #{name} header")
      end
    end

    # Raises `InvalidEmailError` unless every header of *email*, its bodies,
    # and every attachment's file name and media type can be written. Writes
    # nothing. The fields are checked in the order `build` checks them, so
    # both name the same first field.
    def self.check_headers(email : Email) : Nil
      write_headers(IO::Memory.new, email)
      require_utf8_bodies(email)
      email.attachments.each do |attachment|
        attachment_content_type(attachment)
        HeaderField.file_name_parameter("filename", attachment.filename)
      end
    end

    # Raises `InvalidEmailError` unless each body the email has is valid UTF-8.
    private def self.require_utf8_bodies(email : Email) : Nil
      if text_body = email.text_body
        Utf8Text.require(text_body, "The text body")
      end
      if html_body = email.html_body
        Utf8Text.require(html_body, "The HTML body")
      end
    end

    # Writes the email body when no attachments are present.
    #
    # Selects the appropriate MIME structure:
    # - Both text and HTML: multipart/alternative
    # - Only HTML: single-part text/html
    # - Only text: single-part text/plain
    # - Neither: empty body
    private def self.write_body_without_attachments(io : IO, email : Email) : Nil
      has_text = !email.text_body.nil? && !email.text_body.try(&.empty?)
      has_html = !email.html_body.nil? && !email.html_body.try(&.empty?)

      if has_text && has_html
        boundary = generate_boundary
        io << "Content-Type: multipart/alternative; boundary=\"" << boundary << "\"" << CRLF
        io << CRLF
        write_text_part(io, boundary, email.text_body.not_nil!)
        write_html_part(io, boundary, email.html_body.not_nil!)
        io << "--" << boundary << "--" << CRLF
      elsif has_html
        io << "Content-Type: text/html; charset=UTF-8" << CRLF
        io << "Content-Transfer-Encoding: quoted-printable" << CRLF
        io << CRLF
        QuotedPrintable.encode(email.html_body.not_nil!, io)
      elsif has_text
        io << "Content-Type: text/plain; charset=UTF-8" << CRLF
        io << "Content-Transfer-Encoding: quoted-printable" << CRLF
        io << CRLF
        QuotedPrintable.encode(email.text_body.not_nil!, io)
      else
        io << CRLF
      end
    end

    # Writes the email body when attachments are present.
    #
    # Uses multipart/mixed as the top-level content type, with the body
    # content (text/html) nested inside and attachments as separate parts.
    private def self.write_body_with_attachments(io : IO, email : Email) : Nil
      mixed_boundary = generate_boundary

      io << "Content-Type: multipart/mixed; boundary=\"" << mixed_boundary << "\"" << CRLF
      io << CRLF

      has_text = !email.text_body.nil? && !email.text_body.try(&.empty?)
      has_html = !email.html_body.nil? && !email.html_body.try(&.empty?)

      # Write body part(s)
      if has_text && has_html
        alt_boundary = generate_boundary
        io << "--" << mixed_boundary << CRLF
        io << "Content-Type: multipart/alternative; boundary=\"" << alt_boundary << "\"" << CRLF
        io << CRLF
        write_text_part(io, alt_boundary, email.text_body.not_nil!)
        write_html_part(io, alt_boundary, email.html_body.not_nil!)
        io << "--" << alt_boundary << "--" << CRLF
      elsif has_html
        io << "--" << mixed_boundary << CRLF
        io << "Content-Type: text/html; charset=UTF-8" << CRLF
        io << "Content-Transfer-Encoding: quoted-printable" << CRLF
        io << CRLF
        QuotedPrintable.encode(email.html_body.not_nil!, io)
        io << CRLF
      elsif has_text
        io << "--" << mixed_boundary << CRLF
        io << "Content-Type: text/plain; charset=UTF-8" << CRLF
        io << "Content-Transfer-Encoding: quoted-printable" << CRLF
        io << CRLF
        QuotedPrintable.encode(email.text_body.not_nil!, io)
        io << CRLF
      end

      # Write attachment parts
      email.attachments.each do |attachment|
        write_attachment_part(io, mixed_boundary, attachment)
      end

      io << "--" << mixed_boundary << "--" << CRLF
    end

    # Writes a text/plain MIME part within a multipart boundary.
    private def self.write_text_part(io : IO, boundary : String, text : String) : Nil
      io << "--" << boundary << CRLF
      io << "Content-Type: text/plain; charset=UTF-8" << CRLF
      io << "Content-Transfer-Encoding: quoted-printable" << CRLF
      io << CRLF
      QuotedPrintable.encode(text, io)
      io << CRLF
    end

    # Writes a text/html MIME part within a multipart boundary.
    private def self.write_html_part(io : IO, boundary : String, html : String) : Nil
      io << "--" << boundary << CRLF
      io << "Content-Type: text/html; charset=UTF-8" << CRLF
      io << "Content-Transfer-Encoding: quoted-printable" << CRLF
      io << CRLF
      QuotedPrintable.encode(html, io)
      io << CRLF
    end

    # Preflight and serialization use the same escaped name and media type.
    # RFC 5322 section 2.1.1 counts the entire field up to the CRLF.
    private def self.attachment_content_type(attachment : Attachment) : String
      media_type = HeaderField.require_media_type(attachment.mime_type)
      parameter = HeaderField.file_name_parameter("name", attachment.filename)
      if media_type.bytesize > HeaderField::LINE_MAX_LENGTH - "Content-Type: ; ".bytesize - parameter.bytesize
        raise InvalidEmailError.new("Attachment media type and name exceed the 998-character Content-Type line limit")
      end
      "Content-Type: #{media_type}; #{parameter}"
    end

    # Writes a base64-encoded attachment MIME part within a multipart boundary.
    private def self.write_attachment_part(io : IO, boundary : String, attachment : Attachment) : Nil
      io << "--" << boundary << CRLF
      io << attachment_content_type(attachment) << CRLF
      io << "Content-Transfer-Encoding: base64" << CRLF
      io << "Content-Disposition: attachment; "
      io << HeaderField.file_name_parameter("filename", attachment.filename) << CRLF
      io << CRLF

      encoded = Base64.strict_encode(attachment.content)
      # Split base64 into 76-character lines per RFC 2045
      offset = 0
      while offset < encoded.size
        line_end = Math.min(offset + 76, encoded.size)
        io << encoded[offset...line_end] << CRLF
        offset = line_end
      end
    end

    # Generates a unique MIME boundary string using cryptographically secure random bytes.
    def self.generate_boundary : String
      "----=_Amber_#{Random::Secure.hex(16)}"
    end
  end
end
