require "socket"
require "base64"
require "./error"
require "./header_field"

module Amber::Mailer
  # SMTP delivery adapter for sending emails via an SMTP server.
  #
  # Implements the SMTP protocol using Crystal's standard library Socket.
  # Supports STARTTLS (`use_tls`, port 587) and implicit TLS
  # (`use_implicit_tls`, port 465), which need `require "amber/tls"` in the
  # app. Authentication uses PLAIN or LOGIN only when advertised over TLS.
  # TLS is TLS 1.3 only: the server's
  # certificate chain and name are verified, against the Mozilla roots or the
  # certificates in `ca_certificates_file`, and a server that offers no TLS
  # 1.3 fails delivery with an error that names the requirement.
  #
  # ## Usage
  #
  # ```
  # adapter = SMTPAdapter.new(
  #   host: "smtp.example.com",
  #   port: 587,
  #   username: "user@example.com",
  #   password: "secret",
  #   use_tls: true,
  #   helo_domain: "myapp.com"
  # )
  #
  # result = adapter.deliver(email)
  # ```
  #
  # ## SMTP Protocol Flow
  #
  # 1. Connect to SMTP server (and start TLS at once with `use_implicit_tls`)
  # 2. Read server greeting (220)
  # 3. Send EHLO
  # 4. Optionally upgrade to TLS via STARTTLS
  # 5. Re-send EHLO after TLS upgrade
  # 6. Authenticate using an advertised mechanism on the protected connection
  # 7. Send MAIL FROM, RCPT TO, DATA commands
  # 8. Send the MIME message
  # 9. Send QUIT
  class SMTPAdapter < DeliveryAdapter
    Log = ::Log.for(self)

    property host : String
    property port : Int32
    property username : String?
    property password : String?
    property use_tls : Bool
    property use_implicit_tls : Bool
    property ca_certificates_file : String?
    property helo_domain : String

    # How long to wait for the connection to open.
    property connect_timeout : Time::Span
    # How long to wait for ordinary replies. RFC 5321, section
    # 4.5.3.2, recommends five minutes for most replies.
    property read_timeout : Time::Span
    # How long to wait for each write to the server.
    property write_timeout : Time::Span
    # Wait for message acceptance after the final dot (RFC 5321 section 4.5.3.2.6).
    property data_termination_timeout : Time::Span

    # A reply line is at most 512 characters (RFC 5321, section 4.5.3.1.5);
    # reading one line stops at this many bytes.
    REPLY_LINE_MAX_BYTES = 4096
    # The most lines read for one reply.
    REPLY_MAX_LINES = 256_u16

    def initialize(
      @host : String = "localhost",
      @port : Int32 = 25,
      @username : String? = nil,
      @password : String? = nil,
      @use_tls : Bool = false,
      @helo_domain : String = "localhost",
      @use_implicit_tls : Bool = false,
      @ca_certificates_file : String? = nil,
      @connect_timeout : Time::Span = 30.seconds,
      @read_timeout : Time::Span = 5.minutes,
      @write_timeout : Time::Span = 5.minutes,
      @data_termination_timeout : Time::Span = 10.minutes,
    )
    end

    # RFC 4954 section 4: an AUTH response line holds at most 12,288
    # bytes including CRLF.
    AUTH_RESPONSE_MAX_BYTES = 12286_u32

    # Raw bytes whose padded Base64 encoding fits `AUTH_RESPONSE_MAX_BYTES`.
    AUTH_RESPONSE_MAX_RAW_BYTES = AUTH_RESPONSE_MAX_BYTES // 4_u32 * 3_u32

    # Raises `InvalidEmailError` when *encoded_bytes* for *field* exceed
    # the RFC 4954 section 4 response buffer budget before CRLF.
    # Base64 itself emits groups of four.
    def self.require_auth_line_size(encoded_bytes : UInt32, field : String) : Nil
      return if encoded_bytes <= AUTH_RESPONSE_MAX_BYTES
      raise InvalidEmailError.new("SMTP #{field} exceeds the #{AUTH_RESPONSE_MAX_BYTES}-byte encoded line limit")
    end

    # Delivers an email by connecting to the SMTP server and transmitting
    # the message using the SMTP protocol.
    #
    # Returns a `DeliveryResult` indicating whether the delivery succeeded.
    # On failure, the error message contains details about what went wrong.
    def deliver(email : Email) : DeliveryResult
      use_tls = @use_tls
      use_implicit_tls = @use_implicit_tls
      user = @username
      password = @password
      # Refused before connecting when the app does not require "amber/tls".
      {% unless Amber::TLS.has_constant?(:Backend) %}
        if use_tls || use_implicit_tls
          raise Amber::Exceptions::TLSNotCompiledIn.new(Amber::TLS::STARTTLS)
        end
      {% end %}

      # Everything written to the server is checked before the connection
      # opens: an address, a HELO domain or a header that would end its line
      # fails the delivery with nothing sent.
      if refusal = email.delivery_refusal
        return refusal
      end
      begin
        helo_domain = HeaderField.require_helo_domain(@helo_domain)
        if user || password
          check_credential(user, "username")
          check_credential(password, "password")
          unless use_tls || use_implicit_tls
            raise InvalidEmailError.new("SMTP authentication requires TLS")
          end
        end
        envelope = email.envelope
        mime_message = with_crlf_line_endings(email.to_mime)
      rescue ex : InvalidEmailError
        return DeliveryResult.new(is_successful: false, error: "Email was not sent: #{ex.message}")
      end

      begin
        socket = TCPSocket.new(@host, @port, connect_timeout: @connect_timeout)
        socket.read_timeout = @read_timeout
        socket.write_timeout = @write_timeout
      rescue ex : Socket::ConnectError
        return DeliveryResult.new(is_successful: false, error: "SMTP connection failed: #{ex.message}")
      rescue ex : Socket::Error
        return DeliveryResult.new(is_successful: false, error: "SMTP socket error: #{ex.message}")
      end

      io : IO = socket

      begin
        # Implicit TLS starts before the greeting (RFC 8314).
        io = start_tls(socket) if use_implicit_tls

        # Read server greeting
        read_response(io, expected_code: 220)

        # Send EHLO
        offer = send_command(io, "EHLO #{helo_domain}", expected_code: 250)

        # Upgrade to TLS if requested
        if use_tls && !use_implicit_tls
          send_command(io, "STARTTLS", expected_code: 220)
          io = start_tls(socket)

          # Re-send EHLO after TLS upgrade
          offer = send_command(io, "EHLO #{helo_domain}", expected_code: 250)
        end

        # Only the most recent EHLO describes this TLS session.
        authenticate(io, offer, user, password) if user && password

        # Send envelope
        send_command(io, "MAIL FROM:<#{envelope.sender}>", expected_code: 250)

        envelope.list_of_recipients.each do |recipient_address|
          send_command(io, "RCPT TO:<#{recipient_address}>", expected_code: 250)
        end

        # Send message data
        send_command(io, "DATA", expected_code: 354)

        # Send the terminator in the same write as the body. A separate
        # small write can wait for a TCP acknowledgment while the server
        # is still waiting for the dot (RFC 5321 section 4.5.3.2.6).
        io << terminated_data(mime_message)
        io.flush
        # TLS also reads through this socket. QUIT uses the ordinary timeout.
        socket.read_timeout = @data_termination_timeout
        begin
          read_response(io, expected_code: 250)
        ensure
          socket.read_timeout = @read_timeout
        end

        # The server accepted the message with its 250 reply to the end of
        # DATA, so the delivery succeeded whatever happens to QUIT.
        quit(io)

        DeliveryResult.new(is_successful: true)
      rescue ex : SMTPError
        DeliveryResult.new(is_successful: false, error: ex.message)
      rescue ex : Amber::TLS::ClientSessionFailed
        DeliveryResult.new(is_successful: false, error: "SMTP #{ex.message}")
      rescue ex : IO::Error
        DeliveryResult.new(is_successful: false, error: "SMTP connection error: #{ex.message}")
      rescue ex : Socket::Error
        DeliveryResult.new(is_successful: false, error: "SMTP socket error: #{ex.message}")
      ensure
        begin
          io.close unless io.same?(socket)
        rescue IO::Error
        end
        socket.close rescue nil
      end
    end

    # RFC 5321 section 4.5.2: a message line that starts with "." gets one more
    # "." in front, so the server does not take it for the end of DATA (and
    # removes the added dot on receipt).
    # Append the terminating line after escaping all message lines.
    private def terminated_data(message : String) : String
      String.build do |io|
        message.each_line(chomp: false) do |line|
          io << '.' if line.starts_with?('.')
          io << line
        end
        io << "\r\n" unless message.ends_with?("\r\n")
        io << ".\r\n"
      end
    end

    # Says goodbye. A server that answers QUIT with an error, or closes the
    # connection first, has still accepted the message.
    private def quit(io : IO) : Nil
      send_command(io, "QUIT", expected_code: 221)
    rescue ex : SMTPError | IO::Error
      Log.debug { "SMTP QUIT after an accepted message did not complete: #{ex.message}" }
    end

    # Every line break in *message* (CRLF, a lone LF or a lone CR) as CRLF,
    # the only line break SMTP DATA carries (RFC 5321, section 2.3.8).
    private def with_crlf_line_endings(message : String) : String
      message.gsub(/\r\n|\r|\n/, "\r\n")
    end

    # Starts TLS 1.3 over *socket*, verifying the server's certificate
    # against `host`.
    private def start_tls(socket : TCPSocket) : IO
      # Expanded when this method is instantiated, after every file is
      # required, so `require "amber/tls"` may come before or after
      # `require "amber"`.
      {% if Amber::TLS.has_constant?(:Backend) %}
        Amber::TLS::Backend.start_client_session(socket, @host, @ca_certificates_file)
      {% else %}
        raise Amber::Exceptions::TLSNotCompiledIn.new(Amber::TLS::STARTTLS)
      {% end %}
    end

    private def check_credential(value : String?, field : String) : Nil
      raise InvalidEmailError.new("SMTP #{field} is missing") unless value && !value.empty?
      raise InvalidEmailError.new("SMTP #{field} contains a NUL byte") if value.includes?('\0')
      # Compute padded Base64 length without allocating the encoded string.
      encoded_bytes = ((value.bytesize.to_u32 + 2_u32) // 3_u32) * 4_u32
      SMTPAdapter.require_auth_line_size(encoded_bytes, field)
    end

    private def authenticate(io : IO, offer : String, user : String, password : String) : Nil
      offers_plain = false
      offers_login = false
      greeting = true
      offer.each_line do |line|
        # The first line identifies the peer. Extensions start on line two.
        if greeting
          greeting = false
          next
        end
        next unless line.starts_with?("250-") || line.starts_with?("250 ")
        tokens = line.byte_slice(4).upcase.split
        next unless tokens.first? == "AUTH"
        offers_plain ||= tokens.includes?("PLAIN")
        offers_login ||= tokens.includes?("LOGIN")
      end

      # RFC 4616 section 2 includes two NULs for an empty authorization ID.
      # Send a separate response so the AUTH command stays short.
      # With LOGIN also offered, an oversized PLAIN response falls back to
      # LOGIN, whose separate lines each fit the limit (checked earlier).
      if offers_plain && user.bytesize.to_u32 + password.bytesize.to_u32 + 2_u32 <= AUTH_RESPONSE_MAX_RAW_BYTES
        send_command(io, "AUTH PLAIN", expected_code: 334)
        send_command(io, Base64.strict_encode("\0#{user}\0#{password}"), expected_code: 235)
      elsif offers_login
        send_command(io, "AUTH LOGIN", expected_code: 334)
        send_command(io, Base64.strict_encode(user), expected_code: 334)
        send_command(io, Base64.strict_encode(password), expected_code: 235)
      elsif offers_plain
        raise SMTPError.new("SMTP PLAIN response exceeds the #{AUTH_RESPONSE_MAX_BYTES}-byte encoded line limit")
      else
        raise SMTPError.new("SMTP server did not advertise PLAIN or LOGIN")
      end
    end

    # Sends a command to the SMTP server and reads the response.
    #
    # Raises `SMTPError` if the response code does not match the expected code.
    private def send_command(io : IO, command : String, expected_code : UInt16) : String
      io << command << "\r\n"
      io.flush
      read_response(io, expected_code: expected_code)
    end

    # Reads one reply from the SMTP server (RFC 5321, section 4.2).
    #
    # A reply is one or more lines. Each line is a three-digit code, then
    # `-` when more lines follow or a space when it is the last line, then
    # optional text. The last line may also be the three digits alone, as in
    # `250`.
    #
    # Raises `SMTPError` when the server closes the connection before the line
    # end of the last line, sends a line that is not a reply line or is longer
    # than `REPLY_LINE_MAX_BYTES`,
    # sends a code outside 200 to 559 or with a second digit above 5,
    # changes the code between the lines of one reply, sends more than
    # `REPLY_MAX_LINES` lines, or replies with a code other than
    # *expected_code*. A server that stops answering raises
    # `IO::TimeoutError` after the timeout for this reply.
    private def read_response(io : IO, expected_code : UInt16) : String
      response_code : UInt16? = nil
      response = String.build do |buffer|
        line_count = 0_u16
        loop do
          raw_line = io.gets(REPLY_LINE_MAX_BYTES, chomp: false)
          raise SMTPError.new("SMTP server closed connection unexpectedly") if raw_line.nil?
          # A line that fills the limit without ending is refused whole; read
          # in pieces, its tail would pass for the next reply line.
          if raw_line.bytesize >= REPLY_LINE_MAX_BYTES && !raw_line.ends_with?('\n')
            raise SMTPError.new("SMTP reply line is longer than #{REPLY_LINE_MAX_BYTES} bytes")
          end
          # `IO#gets` also returns the rest of a stream that ends inside a line.
          # Without its line end the reply is not complete (RFC 5321 section 4.2).
          raise SMTPError.new("SMTP server closed connection unexpectedly") unless raw_line.ends_with?('\n')
          line = raw_line.chomp
          line_count += 1_u16
          raise SMTPError.new("SMTP reply has more than #{REPLY_MAX_LINES} lines") if line_count > REPLY_MAX_LINES
          buffer << line << "\n"

          separator = line[3]?
          code = line.size >= 3 ? line[0, 3].to_u16?(strict: true) : nil
          # RFC 5321 section 4.2 restricts the first two digits separately.
          unless code && code >= 200_u16 && code <= 559_u16 && code % 100_u16 < 60_u16 &&
                 (separator.nil? || separator == ' ' || separator == '-')
            raise SMTPError.new("SMTP reply line is malformed: #{line[0, 80].inspect}")
          end

          if response_code && response_code != code
            raise SMTPError.new("SMTP multiline reply changed code from #{response_code} to #{code}")
          end
          response_code = code
          break unless separator == '-'
        end
      end

      unless response_code == expected_code
        raise SMTPError.new("Expected SMTP response #{expected_code}, got: #{response.strip}")
      end

      response
    end
  end

  # Raised when an SMTP protocol error occurs during email delivery.
  class SMTPError < Error
  end
end
