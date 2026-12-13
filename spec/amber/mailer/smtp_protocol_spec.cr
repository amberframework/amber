require "../../spec_helper"

# An SMTP server on a local port that records every byte it is sent and
# answers from a table of replies, so a spec sees the exact bytes the adapter
# writes and can answer in any form RFC 5321 allows.
private class RecordingSMTPServer
  getter received = IO::Memory.new
  getter connection_count = 0
  getter port : Int32

  # Replies, written to the wire exactly as given.
  property greeting = "220 ready\r\n"
  property ehlo_reply = "250-mail.example\r\n250 OK\r\n"
  property mail_reply = "250 OK\r\n"
  property rcpt_reply = "250 OK\r\n"
  property data_reply = "354 Go\r\n"
  property accepted_reply = "250 OK queued\r\n"
  # `nil` closes the connection in place of answering QUIT.
  property quit_reply : String? = "221 Bye\r\n"

  @server : TCPServer
  @finished = Channel(Nil).new(1)

  def initialize
    @server = TCPServer.new("127.0.0.1", 0)
    @port = @server.local_address.port
    spawn { serve }
  end

  def list_of_commands : Array(String)
    wire = received.to_s
    envelope = wire.split("DATA\r\n", 2).first
    envelope.split("\r\n", remove_empty: true)
  end

  def message : String
    received.to_s.split("DATA\r\n", 2).last.split("\r\n.\r\n", 2).first
  end

  def close : Nil
    @server.close
    select
    when @finished.receive
    when timeout(2.seconds)
    end
  end

  private def serve : Nil
    while client = @server.accept?
      @connection_count += 1
      begin
        converse(client)
      rescue IO::Error
      ensure
        client.close
      end
    end
  rescue IO::Error
  ensure
    @finished.send(nil)
  end

  private def converse(client : TCPSocket) : Nil
    client.read_timeout = 2.seconds
    client << greeting
    client.flush
    is_reading_message = false
    while line = client.gets(chomp: false)
      received << line
      if is_reading_message
        next unless line == ".\r\n"
        is_reading_message = false
        client << accepted_reply
      elsif line.starts_with?("EHLO")
        client << ehlo_reply
      elsif line.starts_with?("MAIL FROM:")
        client << mail_reply
      elsif line.starts_with?("RCPT TO:")
        client << rcpt_reply
      elsif line == "DATA\r\n"
        is_reading_message = true
        client << data_reply
      elsif line == "QUIT\r\n"
        reply = quit_reply
        break unless reply
        client << reply
        client.flush
        break
      else
        client << "500 Unrecognized\r\n"
      end
      client.flush
    end
  end
end

private def with_recording_server(&)
  server = RecordingSMTPServer.new
  begin
    yield server
  ensure
    server.close
  end
end

private def adapter_for(server : RecordingSMTPServer, **options) : Amber::Mailer::SMTPAdapter
  Amber::Mailer::SMTPAdapter.new(**{host: "127.0.0.1", port: server.port, use_tls: false, read_timeout: 2.seconds}.merge(options))
end

private def plain_email(**fields) : Amber::Mailer::Email
  Amber::Mailer::Email.new(**{to: ["alice@example.com"], from: "app@example.com", subject: "Hello", text_body: "Body"}.merge(fields))
end

describe "Amber::Mailer::SMTPAdapter and the SMTP envelope" do
  it "writes one command per recipient and nothing else" do
    with_recording_server do |server|
      email = plain_email(to: ["alice@example.com", "Bob <bob@example.com>"], cc: ["carol@example.com"], bcc: ["dave@example.com"], from: "The App <app@example.com>")

      result = adapter_for(server).deliver(email)

      result.is_successful.should be_true
      server.list_of_commands.should eq([
        "EHLO localhost",
        "MAIL FROM:<app@example.com>",
        "RCPT TO:<alice@example.com>",
        "RCPT TO:<bob@example.com>",
        "RCPT TO:<carol@example.com>",
        "RCPT TO:<dave@example.com>",
      ])
    end
  end

  {
    "a recipient"      => plain_email(to: ["victim@example.com>\r\nRCPT TO:<attacker@evil.example"]),
    "a Cc recipient"   => plain_email(cc: ["victim@example.com>\nRCPT TO:<attacker@evil.example"]),
    "a Bcc recipient"  => plain_email(bcc: ["victim@example.com>\r\nDATA\r\nSubject: forged\r\n\r\n.\r\nQUIT"]),
    "the From address" => plain_email(from: "app@example.com>\r\nRCPT TO:<attacker@evil.example"),
  }.each do |description, email|
    it "sends nothing when #{description} holds a line break" do
      with_recording_server do |server|
        result = adapter_for(server).deliver(email)

        result.is_successful.should be_false
        result.error.to_s.should start_with("Email was not sent: ")
        server.connection_count.should eq(0)
        server.received.to_s.should eq("")
      end
    end
  end

  it "sends nothing when a recipient holds an angle bracket or a space" do
    with_recording_server do |server|
      {"victim@example.com> SIZE=1", "a@example.com> <b@example.com"}.each do |recipient|
        result = adapter_for(server).deliver(plain_email(bcc: [recipient]))

        result.is_successful.should be_false
      end
      server.connection_count.should eq(0)
    end
  end

  it "sends nothing when the HELO domain is not a domain" do
    with_recording_server do |server|
      result = adapter_for(server, helo_domain: "app.example\r\nMAIL FROM:<forged@example.com>").deliver(plain_email)

      result.is_successful.should be_false
      result.error.to_s.should contain("HELO domain")
      server.connection_count.should eq(0)
    end
  end

  it "sends nothing when a header holds a line break" do
    with_recording_server do |server|
      result = adapter_for(server).deliver(plain_email(subject: "Hello\r\nBcc: attacker@evil.example"))

      result.is_successful.should be_false
      result.error.to_s.should contain("The subject")
      server.connection_count.should eq(0)
    end
  end

  {
    "a comma-separated string"                   => plain_email(to: ["attacker@evil.example,victim@example.com"]),
    "an address before an angle-bracket address" => plain_email(cc: ["attacker@evil.example, <victim@example.com>"]),
    "a group"                                    => plain_email(reply_to: "list:attacker@evil.example;"),
    "an address outside ASCII"                   => plain_email(bcc: ["jöhn@example.com"]),
  }.each do |description, email|
    it "sends nothing when an address field holds #{description}" do
      with_recording_server do |server|
        result = adapter_for(server).deliver(email)

        result.is_successful.should be_false
        server.connection_count.should eq(0)
      end
    end
  end

  it "names in the headers exactly the recipients it names in the envelope, apart from Bcc" do
    with_recording_server do |server|
      email = plain_email(
        to: ["Alice Smith <alice@example.com>", "bob@example.com"],
        cc: [%("Jones, Carol" <carol@example.com>)],
        bcc: ["dave@example.com"],
      )

      adapter_for(server).deliver(email).is_successful.should be_true

      list_of_envelope_recipients = server.list_of_commands.select(&.starts_with?("RCPT TO:<")).map { |command| command.lchop("RCPT TO:<").rchop(">") }
      list_of_envelope_recipients.should eq(["alice@example.com", "bob@example.com", "carol@example.com", "dave@example.com"])
      header_block = server.message.split("\r\n\r\n", 2).first
      header_block.should contain("To: Alice Smith <alice@example.com>, bob@example.com\r\n")
      header_block.should contain(%(Cc: "Jones, Carol" <carol@example.com>\r\n))
      # Check the generated ID separately because it shares the sender domain.
      list_of_lines = header_block.split("\r\n")
      list_of_ids = list_of_lines.select(&.starts_with?("Message-ID: "))
      list_of_ids.size.should eq(1)
      list_of_ids.first.matches?(/\AMessage-ID: <[0-9a-f]{32}@example\.com>\z/).should be_true
      list_of_lines.reject(&.starts_with?("Message-ID: ")).join("\r\n").scan(/[A-Za-z0-9.]+@example\.com/).map(&.[0]).uniq.sort.should eq(["alice@example.com", "app@example.com", "bob@example.com", "carol@example.com"])
    end
  end

  it "sends nothing when the email has no recipients" do
    with_recording_server do |server|
      result = adapter_for(server).deliver(plain_email(to: [] of String))

      result.is_successful.should be_false
      server.connection_count.should eq(0)
    end
  end
end

describe "Amber::Mailer::SMTPAdapter and the message it writes" do
  it "writes the message with CRLF line breaks, quoted-printable text and stuffed dots" do
    with_recording_server do |server|
      email = plain_email(text_body: "first=line\n.starts with a dot\n..two dots\nlast")

      result = adapter_for(server).deliver(email)

      result.is_successful.should be_true
      wire = server.received.to_s
      wire.gsub("\r\n", "").should_not contain("\n")
      wire.gsub("\r\n", "").should_not contain("\r")
      server.message.should end_with("\r\n\r\nfirst=3Dline\r\n..starts with a dot\r\n...two dots\r\nlast")
      wire.should end_with("last\r\n.\r\nQUIT\r\n")
    end
  end
end

describe "Amber::Mailer::SMTPAdapter and server replies" do
  it "accepts a reply that is three digits alone" do
    with_recording_server do |server|
      server.ehlo_reply = "250\r\n"
      server.mail_reply = "250\r\n"
      server.accepted_reply = "250\r\n"

      adapter_for(server).deliver(plain_email).is_successful.should be_true
    end
  end

  it "accepts a reply of several lines" do
    with_recording_server do |server|
      server.greeting = "220-mail.example ESMTP\r\n220-second line\r\n220 ready\r\n"
      server.ehlo_reply = "250-mail.example\r\n250-SIZE 1000\r\n250-8BITMIME\r\n250\r\n"

      adapter_for(server).deliver(plain_email).is_successful.should be_true
    end
  end

  it "accepts replies that end with a lone LF" do
    with_recording_server do |server|
      server.ehlo_reply = "250-mail.example\n250 OK\n"

      adapter_for(server).deliver(plain_email).is_successful.should be_true
    end
  end

  it "fails when a recipient is refused" do
    with_recording_server do |server|
      server.rcpt_reply = "550 No such user\r\n"

      result = adapter_for(server).deliver(plain_email)

      result.is_successful.should be_false
      result.error.to_s.should contain("550 No such user")
    end
  end

  it "fails on a line that is not a reply line" do
    with_recording_server do |server|
      server.ehlo_reply = "hello there\r\n"

      result = adapter_for(server).deliver(plain_email)

      result.is_successful.should be_false
      result.error.to_s.should contain("malformed")
    end
  end

  it "fails on a reply with more lines than the limit" do
    with_recording_server do |server|
      server.ehlo_reply = ("250-more\r\n" * (Amber::Mailer::SMTPAdapter::REPLY_MAX_LINES + 1)) + "250 OK\r\n"

      result = adapter_for(server).deliver(plain_email)

      result.is_successful.should be_false
      result.error.to_s.should contain("more than")
    end
  end

  it "fails on a reply line longer than the limit, read as one line" do
    with_recording_server do |server|
      # Read in pieces, the tail of this line would be taken for a complete
      # "250 OK" reply.
      server.ehlo_reply = "250-" + ("x" * (Amber::Mailer::SMTPAdapter::REPLY_LINE_MAX_BYTES - 4)) + "250 OK\r\n"

      result = adapter_for(server).deliver(plain_email)

      result.is_successful.should be_false
      result.error.to_s.should contain("longer than")
      server.list_of_commands.should eq(["EHLO localhost"])
    end
  end

  it "fails after the read timeout when the server stops answering" do
    with_recording_server do |server|
      server.ehlo_reply = ""
      result = Amber::Mailer::DeliveryResult.new

      elapsed = Time.measure do
        result = adapter_for(server, read_timeout: 200.milliseconds).deliver(plain_email)
      end

      result.is_successful.should be_false
      elapsed.should be < 1.5.seconds
    end
  end

  it "counts the delivery as successful when the server accepted the message and then refuses QUIT" do
    with_recording_server do |server|
      server.quit_reply = "421 Shutting down\r\n"

      adapter_for(server).deliver(plain_email).is_successful.should be_true
    end
  end

  it "counts the delivery as successful when the server accepted the message and then closes the connection" do
    with_recording_server do |server|
      server.quit_reply = nil

      adapter_for(server).deliver(plain_email).is_successful.should be_true
    end
  end
end
