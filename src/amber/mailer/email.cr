module Amber::Mailer
  # Represents a file attachment to be included in an email message.
  #
  # Attachments are encoded as base64 in the MIME message body and included
  # as separate MIME parts with appropriate Content-Disposition headers.
  #
  # ## Example
  #
  # ```
  # attachment = Attachment.new(
  #   filename: "report.pdf",
  #   content: File.read("report.pdf"),
  #   mime_type: "application/pdf"
  # )
  # ```
  #
  # Given `Bytes`, the attachment keeps its own copy, so a caller that reuses
  # its buffer afterwards does not change the bytes that are sent. Given a
  # `String`, it keeps the String's bytes without a copy, since a String
  # never changes. The content is set once, at construction, and is
  # read-only: writing into `content` raises, so every copy of this struct
  # (an email already built, one `MemoryAdapter` recorded) keeps the same
  # bytes.
  struct Attachment
    property filename : String
    getter content : Bytes
    property mime_type : String

    def initialize(@filename : String, content : Bytes, @mime_type : String = "application/octet-stream")
      @content = read_only(content.dup)
    end

    # Attaches the bytes of *content* without copying them: a String never
    # changes once built, so its bytes cannot change under the attachment.
    def initialize(@filename : String, content : String, @mime_type : String = "application/octet-stream")
      @content = read_only(content.to_slice)
    end

    private def read_only(bytes : Bytes) : Bytes
      Bytes.new(bytes.to_unsafe, bytes.size, read_only: true)
    end
  end

  # Represents a fully constructed email message ready for delivery.
  #
  # An Email contains all the headers, body content, and attachments needed
  # to generate a complete MIME message. Emails are typically built by the
  # `Base` mailer class and passed to a `DeliveryAdapter` for sending.
  #
  # ## Example
  #
  # ```
  # email = Email.new(
  #   to: ["user@example.com"],
  #   from: "app@example.com",
  #   subject: "Hello",
  #   html_body: "<h1>Hello!</h1>",
  #   text_body: "Hello!"
  # )
  #
  # mime_message = email.to_mime
  # ```
  struct Email
    property to : Array(String)
    property from : String
    property subject : String
    property cc : Array(String)
    property bcc : Array(String)
    property reply_to : String?
    property html_body : String?
    property text_body : String?
    property headers : Hash(String, String)
    property attachments : Array(Attachment)

    def initialize(
      @to : Array(String) = [] of String,
      @from : String = "",
      @subject : String = "",
      @cc : Array(String) = [] of String,
      @bcc : Array(String) = [] of String,
      @reply_to : String? = nil,
      @html_body : String? = nil,
      @text_body : String? = nil,
      @headers : Hash(String, String) = {} of String => String,
      @attachments : Array(Attachment) = [] of Attachment,
    )
    end

    # Generates a complete MIME-formatted email message string.
    #
    # The MIME structure depends on the content present:
    # - Text only: single-part text/plain
    # - HTML only: single-part text/html
    # - Text + HTML: multipart/alternative
    # - With attachments: multipart/mixed wrapping the body parts
    def to_mime : String
      MimeBuilder.build(self)
    end

    # Returns all recipient addresses (to + cc + bcc) for SMTP envelope delivery.
    def all_recipients : Array(String)
      to + cc + bcc
    end

    # The From address as one mailbox. Raises `InvalidEmailError` when `from`
    # is not exactly one mailbox.
    def sender_mailbox : Mailbox
      Mailbox.parse(from, "The From address")
    end

    # Each To entry as one mailbox. Raises `InvalidEmailError` when an entry
    # is not exactly one mailbox.
    def list_of_to_mailboxes : Array(Mailbox)
      to.map { |entry| Mailbox.parse(entry, "A To address") }
    end

    # Each Cc entry as one mailbox.
    def list_of_cc_mailboxes : Array(Mailbox)
      cc.map { |entry| Mailbox.parse(entry, "A Cc address") }
    end

    # Each Bcc entry as one mailbox.
    def list_of_bcc_mailboxes : Array(Mailbox)
      bcc.map { |entry| Mailbox.parse(entry, "A Bcc address") }
    end

    # The Reply-To address as one mailbox, when the email has one.
    def reply_to_mailbox : Mailbox?
      address = reply_to
      return nil unless address
      Mailbox.parse(address, "The Reply-To address")
    end

    # The sender and recipients SMTP is given, taken from the same parsed
    # mailboxes the headers are written from, so the envelope and the
    # headers always name the same people.
    #
    # Raises `InvalidEmailError` when an address is not exactly one mailbox
    # or the email has no recipients.
    def envelope : Envelope
      list_of_recipients = (list_of_to_mailboxes + list_of_cc_mailboxes + list_of_bcc_mailboxes).map(&.to_envelope)
      raise InvalidEmailError.new("The email has no recipients") if list_of_recipients.empty?
      Envelope.new(sender_mailbox.to_envelope, list_of_recipients)
    end

    # Checks everything written into the message's headers and the SMTP
    # envelope, and the encoding of the bodies, and raises
    # `InvalidEmailError` naming the first field that fails:
    #
    # - every address is exactly one mailbox, and there is at least one
    #   recipient;
    # - no address header line exceeds 998 characters (RFC 5322 section
    #   2.1.1);
    # - the subject, custom header values and attachment file names hold no
    #   carriage return, line feed or NUL, and the subject and custom header
    #   values hold no other control character than HTAB;
    # - display names, the subject, custom header values and attachment file
    #   names hold no character that sets the reading direction (U+202A to
    #   U+202E, U+2066 to U+2069);
    # - the subject, custom header values, both bodies and attachment file
    #   names are valid UTF-8;
    # - each custom header name is printable ASCII without ":", at most 64
    #   characters, and not a header the mailer writes itself;
    # - attachment media types are RFC 2045 `type/subtype` tokens, and
    #   attachment file names are nonempty and fit their header line;
    # - the email holds at most one Message-ID, and a supplied one is a
    #   nonblank RFC 5322 section 3.6.4 msg-id that fits on one line.
    def validate! : Nil
      envelope
      MimeBuilder.check_headers(self)
    end

    # The failed result every delivery adapter returns for an email that
    # `validate!` refuses, or `nil` when the email may be delivered. Each
    # adapter Amber ships asks this first, and so does `Base#deliver`, so an
    # email is refused the same way whichever adapter is configured.
    def delivery_refusal : DeliveryResult?
      validate!
      nil
    rescue ex : InvalidEmailError
      DeliveryResult.new(is_successful: false, error: "Email was not sent: #{ex.message}")
    end
  end

  # The sender and recipient addresses of an SMTP envelope (RFC 5321).
  record Envelope, sender : String, list_of_recipients : Array(String)

  # Represents the result of an email delivery attempt.
  #
  # Contains a success flag and an optional error message for failed deliveries.
  struct DeliveryResult
    property is_successful : Bool
    property error : String?

    def initialize(@is_successful : Bool = true, @error : String? = nil)
    end
  end
end
