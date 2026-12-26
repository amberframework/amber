require "../../spec_helper"
require "../../support/https_app_probe"

# A mock SMTP server that runs on a local TCP port and records commands.
# Used to verify the SMTP protocol implementation without connecting
# to an actual mail server.
class MockSMTPServer
  getter list_of_received_commands : Array(String) = [] of String
  getter received_data : String = ""
  property is_running : Bool = false

  @server : TCPServer?
  @auth_required : Bool
  @port : Int32

  def initialize(@port : Int32, @auth_required : Bool = false)
  end

  def port : Int32
    @port
  end

  def start : Nil
    @is_running = true
    @server = TCPServer.new("127.0.0.1", @port)

    spawn do
      begin
        while @is_running
          if server = @server
            if client = server.accept?
              handle_client(client)
            end
          end
        end
      rescue ex : IO::Error
        # Server was closed
      end
    end

    # Give the server a moment to start
    sleep(50.milliseconds)
  end

  def stop : Nil
    @is_running = false
    @server.try(&.close)
  end

  private def handle_client(client : TCPSocket) : Nil
    # Send greeting
    client.puts "220 mock.smtp.server ESMTP ready"

    in_data_mode = false

    while line = client.gets
      line = line.strip

      if in_data_mode
        if line == "."
          in_data_mode = false
          client.puts "250 OK message queued"
        else
          @received_data += line + "\n"
        end
        next
      end

      @list_of_received_commands << line

      case
      when line.starts_with?("EHLO")
        if @auth_required
          client.puts "250-mock.smtp.server Hello"
          client.puts "250-AUTH LOGIN PLAIN"
          client.puts "250 OK"
        else
          client.puts "250-mock.smtp.server Hello"
          client.puts "250 OK"
        end
      when line.starts_with?("AUTH LOGIN")
        client.puts "334 VXNlcm5hbWU6" # "Username:" in base64
      when line == Base64.strict_encode("testuser")
        client.puts "334 UGFzc3dvcmQ6" # "Password:" in base64
      when line == Base64.strict_encode("testpass")
        client.puts "235 Authentication successful"
      when line.starts_with?("MAIL FROM:")
        client.puts "250 OK"
      when line.starts_with?("RCPT TO:")
        client.puts "250 OK"
      when line == "DATA"
        in_data_mode = true
        client.puts "354 Start mail input"
      when line == "QUIT"
        client.puts "221 Bye"
        client.close
        break
      else
        client.puts "500 Unrecognized command"
      end
    end
  rescue ex : IO::Error
    # Client disconnected
  end
end

describe Amber::Mailer::SMTPAdapter do
  describe ".require_auth_line_size" do
    it "allows a single padded group" do
      Amber::Mailer::SMTPAdapter.require_auth_line_size(4_u32, "password").should be_nil
    end

    context "at the boundary: 12286 bytes before CRLF" do
      it "fits the complete response buffer" do
        Amber::Mailer::SMTPAdapter.require_auth_line_size(12286_u32, "password").should be_nil
      end
    end

    context "just past the boundary: byte 12287" do
      it "names the credential without including its value" do
        error = expect_raises(Amber::Mailer::InvalidEmailError) do
          Amber::Mailer::SMTPAdapter.require_auth_line_size(12287_u32, "password")
        end
        error.message.should eq("SMTP password exceeds the 12286-byte encoded line limit")
      end
    end
  end

  describe "#initialize" do
    it "creates an adapter with default values" do
      adapter = Amber::Mailer::SMTPAdapter.new
      adapter.host.should eq("localhost")
      adapter.port.should eq(25)
      adapter.username.should be_nil
      adapter.password.should be_nil
      adapter.use_tls.should be_false
      adapter.helo_domain.should eq("localhost")
      adapter.connect_timeout.should eq 30.seconds
      adapter.read_timeout.should eq 5.minutes
      adapter.write_timeout.should eq 5.minutes
      adapter.data_termination_timeout.should eq 10.minutes

      settings = Amber::Configuration::MailerConfig.from_yaml("adapter: smtp")
      adapter = Amber::Mailer::Configuration.from_settings(settings).build_adapter
      fail "Expected SMTP adapter" unless adapter.is_a?(Amber::Mailer::SMTPAdapter)
      adapter.read_timeout.should eq 5.minutes
      adapter.data_termination_timeout.should eq 10.minutes
    end

    it "creates an adapter with custom values" do
      adapter = Amber::Mailer::SMTPAdapter.new(
        host: "smtp.example.com",
        port: 587,
        username: "user",
        password: "pass",
        use_tls: false,
        helo_domain: "myapp.com",
      )

      adapter.host.should eq("smtp.example.com")
      adapter.port.should eq(587)
      adapter.username.should eq("user")
      adapter.password.should eq("pass")
      adapter.use_tls.should be_false
      adapter.helo_domain.should eq("myapp.com")
    end
  end

  describe "#deliver" do
    it "sends an email via SMTP protocol" do
      port = 30025
      server = MockSMTPServer.new(port)
      server.start

      begin
        adapter = Amber::Mailer::SMTPAdapter.new(
          host: "127.0.0.1",
          port: port,
          use_tls: false,
          helo_domain: "test.local",
        )

        email = Amber::Mailer::Email.new(
          to: ["alice@example.com"],
          from: "sender@example.com",
          subject: "Test Email",
          text_body: "Hello, World!",
        )

        result = adapter.deliver(email)
        result.is_successful.should be_true

        # Verify SMTP commands were sent
        commands = server.list_of_received_commands
        commands.any?(&.starts_with?("EHLO test.local")).should be_true
        commands.any?(&.starts_with?("MAIL FROM:<sender@example.com>")).should be_true
        commands.any?(&.starts_with?("RCPT TO:<alice@example.com>")).should be_true
        commands.should contain("DATA")
        commands.should contain("QUIT")
      ensure
        server.stop
      end
    end

    it "sends RCPT TO for all recipients including cc and bcc" do
      port = 30026
      server = MockSMTPServer.new(port)
      server.start

      begin
        adapter = Amber::Mailer::SMTPAdapter.new(
          host: "127.0.0.1",
          port: port,
          use_tls: false,
        )

        email = Amber::Mailer::Email.new(
          to: ["to@example.com"],
          from: "sender@example.com",
          cc: ["cc@example.com"],
          bcc: ["bcc@example.com"],
          text_body: "Test",
        )

        result = adapter.deliver(email)
        result.is_successful.should be_true

        commands = server.list_of_received_commands
        commands.any?(&.starts_with?("RCPT TO:<to@example.com>")).should be_true
        commands.any?(&.starts_with?("RCPT TO:<cc@example.com>")).should be_true
        commands.any?(&.starts_with?("RCPT TO:<bcc@example.com>")).should be_true
      ensure
        server.stop
      end
    end

    it "authenticates with AUTH LOGIN over TLS and sends both encoded credentials" do
      outcome = HTTPSAppProbe.outcome
      outcome.value_for("auth_login").should eq("LOGIN verified"), outcome.output
      outcome.value_for("auth_login_body").should eq("true")
    end

    context "at the boundary: RFC 4954 section 4 authentication responses" do
      it "sends dQ== and cA== for one-byte values and accepts the last complete Base64 group" do
        Base64.strict_encode("u").should eq("dQ==")
        Base64.strict_encode("p").should eq("cA==")
        Base64.strict_encode("p" * 9213).bytesize.should eq(12284)
        outcome = HTTPSAppProbe.outcome
        {"minimum", "maximum"}.each do |label|
          outcome.value_for("auth_#{label}").should eq("LOGIN verified"), outcome.output
          outcome.value_for("auth_#{label}_body").should eq("true")
        end
      end

      it "uses the protected EHLO offer to send the RFC 4616 PLAIN response" do
        outcome = HTTPSAppProbe.outcome
        outcome.value_for("auth_plain").should eq("PLAIN verified"), outcome.output
        outcome.value_for("auth_plain_body").should eq("true")
        outcome.value_for("auth_plain_maximum").should eq("PLAIN verified")
        outcome.value_for("auth_plain_maximum_body").should eq("true")
      end
    end

    context "just past the boundary: incomplete, oversized or unprotected authentication" do
      it "counts the username and two separators in a PLAIN response" do
        outcome = HTTPSAppProbe.outcome
        outcome.value_for("auth_plain_over").should eq("SMTP PLAIN response exceeds the 12286-byte encoded line limit")
        outcome.value_for("auth_plain_over_body").should eq("false")
      end

      it "falls back to LOGIN when a PLAIN response would be oversized and LOGIN is also offered" do
        outcome = HTTPSAppProbe.outcome
        outcome.value_for("auth_plain_over_login").should eq("LOGIN verified"), outcome.output
        outcome.value_for("auth_plain_over_login_body").should eq("true")
      end

      it "refuses a stale offer and a partial mechanism name before the envelope" do
        outcome = HTTPSAppProbe.outcome
        {"stale", "partial"}.each do |label|
          outcome.value_for("auth_#{label}").should eq("SMTP server did not advertise PLAIN or LOGIN"), outcome.output
          outcome.value_for("auth_#{label}_body").should eq("false")
        end
      end

      it "checks credentials before opening a connection and never sends them in the clear" do
        server = MockSMTPServer.new(30027, auth_required: true)
        server.start
        begin
          email = Amber::Mailer::Email.new(to: ["a@b"], from: "s@d", text_body: "Body")
          Base64.strict_encode("p" * 9214).bytesize.should eq(12288)
          {
            {"", "p", "SMTP username is missing"},
            {"u", "", "SMTP password is missing"},
            {"u", nil, "SMTP password is missing"},
            {nil, "p", "SMTP username is missing"},
            {"u", "p\0q", "SMTP password contains a NUL byte"},
            {"u\0v", "p", "SMTP username contains a NUL byte"},
            {"u", "p" * 9214, "SMTP password exceeds the 12286-byte encoded line limit"},
            {"u" * 9214, "p", "SMTP username exceeds the 12286-byte encoded line limit"},
            {"u", "p", "SMTP authentication requires TLS"},
          }.each do |username, password, expected|
            adapter = Amber::Mailer::SMTPAdapter.new(host: "127.0.0.1", port: server.port,
              username: username, password: password, use_tls: false)
            result = adapter.deliver(email)
            result.is_successful.should be_false
            result.error.should eq("Email was not sent: #{expected}")
            server.list_of_received_commands.should be_empty
            server.received_data.should eq("")
          end
        ensure
          server.stop
        end
      end
    end

    it "sends the MIME message as DATA content" do
      port = 30028
      server = MockSMTPServer.new(port)
      server.start

      begin
        adapter = Amber::Mailer::SMTPAdapter.new(
          host: "127.0.0.1",
          port: port,
          use_tls: false,
        )

        email = Amber::Mailer::Email.new(
          to: ["alice@example.com"],
          from: "sender@example.com",
          subject: "Data Test",
          text_body: "Hello from SMTP",
        )

        adapter.deliver(email)

        data = server.received_data
        data.should contain("From: sender@example.com")
        data.should contain("Subject: Data Test")
        data.should contain("Hello from SMTP")
      ensure
        server.stop
      end
    end

    it "doubles a leading dot so a body line of one dot does not end DATA" do
      port = 30029
      server = MockSMTPServer.new(port)
      server.start

      begin
        adapter = Amber::Mailer::SMTPAdapter.new(host: "127.0.0.1", port: port, use_tls: false)
        email = Amber::Mailer::Email.new(
          to: ["alice@example.com"],
          from: "sender@example.com",
          subject: "Dots",
          text_body: "before\r\n.\r\n.hidden\r\nafter",
        )

        result = adapter.deliver(email)

        result.is_successful.should be_true
        server.received_data.should contain("before\n..\n..hidden\nafter")
      ensure
        server.stop
      end
    end

    it "returns a failure result when connection is refused" do
      adapter = Amber::Mailer::SMTPAdapter.new(
        host: "127.0.0.1",
        port: 39999,
        use_tls: false,
      )

      email = Amber::Mailer::Email.new(
        to: ["a@example.com"],
        from: "b@example.com",
        text_body: "Fail",
      )

      result = adapter.deliver(email)
      result.is_successful.should be_false
      result.error.should_not be_nil
    end
  end
end

# What the client writes inside TLS from the envelope to the end.
private LIST_OF_ENVELOPE_LINES = [
  "TLS client: MAIL FROM:<sender@example.com>\r\n",
  "TLS client: RCPT TO:<recipient@example.com>\r\n",
  "TLS client: DATA\r\n",
  "TLS client: recorded body\r\n.\r\n",
  "TLS client: QUIT\r\n",
]

# The lines the client wrote in the recorded conversation *name*.
private def client_lines(name : String) : Array(String)
  HTTPSAppProbe.outcome.lines_for(name).select(&.includes?(" client: "))
end

describe "Amber::Mailer::SMTPAdapter and the AUTH response line (RFC 4954 section 4)" do
  {
    {"recorded_login_minimum", "LOGIN", "a one-byte username and password", ["dQ==", "cA=="]},
    {"recorded_plain_minimum", "PLAIN", "a one-byte username and password", ["AHUAcA=="]},
    {"recorded_login_long_password", "LOGIN", "a 9,213-byte password", ["dQ==", "cHBw" * 3071]},
    {"recorded_login_long_username", "LOGIN", "a 9,213-byte username", ["dXV1" * 3071, "cA=="]},
    {"recorded_plain_maximum", "PLAIN", "a 9,213-byte response", ["AHUA" + "cHBw" * 3070]},
  }.each do |name, mechanism, description, list_of_responses|
    context "at the boundary: #{description} with #{mechanism}" do
      it "ends every response with CRLF, inside TLS, before the envelope" do
        list_of_responses.max_of(&.bytesize).should be <= 12_284
        HTTPSAppProbe.outcome.value_for(name).should eq "delivered"
        client_lines(name).should eq(
          ["TLS client: EHLO localhost\r\n", "TLS client: AUTH #{mechanism}\r\n"] +
          list_of_responses.map { |response| "TLS client: #{response}\r\n" } +
          LIST_OF_ENVELOPE_LINES)
      end
    end
  end

  context "just past the boundary: a username or password of 9,214 bytes" do
    it "refuses each before it connects, so the server's next conversation is the next delivery" do
      outcome = HTTPSAppProbe.outcome

      outcome.value_for("recorded_username_over").should eq "Email was not sent: SMTP username exceeds the 12286-byte encoded line limit"
      outcome.value_for("recorded_password_over").should eq "Email was not sent: SMTP password exceeds the 12286-byte encoded line limit"
      outcome.value_for("recorded_after_refusals").should eq "delivered"
      client_lines("recorded_after_refusals").should eq(
        ["TLS client: EHLO localhost\r\n", "TLS client: AUTH PLAIN\r\n", "TLS client: AHUAcA==\r\n"] + LIST_OF_ENVELOPE_LINES)
    end
  end

  context "just past the boundary: a PLAIN response of 9,214 bytes" do
    it "stops after EHLO when the server offers PLAIN alone" do
      HTTPSAppProbe.outcome.value_for("recorded_plain_over").should eq "SMTP PLAIN response exceeds the 12286-byte encoded line limit"
      client_lines("recorded_plain_over").should eq ["TLS client: EHLO localhost\r\n"]
    end

    it "sends the username and the password with LOGIN when the server offers both" do
      HTTPSAppProbe.outcome.value_for("recorded_plain_over_with_login").should eq "delivered"
      client_lines("recorded_plain_over_with_login").should eq(
        ["TLS client: EHLO localhost\r\n", "TLS client: AUTH LOGIN\r\n", "TLS client: dQ==\r\n", "TLS client: #{"cHBw" * 3070}cA==\r\n"] +
        LIST_OF_ENVELOPE_LINES)
    end
  end
end
