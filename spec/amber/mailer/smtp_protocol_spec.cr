require "../../spec_helper"

# An SMTP server on a local port that records every byte it is sent and
# answers from a table of replies, so a spec sees the exact bytes the adapter
# writes and can answer in any form RFC 5321 allows.
private class RecordingSMTPServer
  getter received = IO::Memory.new
  # Everything the server wrote before the client's first line, by connection.
  getter list_of_greetings_sent = [] of String
  # When true the server sends nothing after its greeting and reads on.
  property? closes_after_greeting = false
  # How long `close` and `wait_for_conversation_to_end` wait.
  CLOSE_WAIT = 5.seconds

  getter connection_count = 0
  getter port : UInt16
  getter? has_stopped_serving = false

  # Replies, written to the wire exactly as given. A reply without its line end
  # is cut off: the server ends its side of the connection after it and still
  # records what the client sends. An empty one leaves the client waiting.
  property greeting = "220 ready\r\n"
  property ehlo_reply = "250-mail.example\r\n250 OK\r\n"
  property mail_reply = "250 OK\r\n"
  property rcpt_reply = "250 OK\r\n"
  property data_reply = "354 Go\r\n"
  property rcpt_delay = 0.milliseconds
  property quit_delay = 0.milliseconds
  property acceptance_delay = 0.milliseconds
  # When true the server never answers the DATA terminator: it waits for
  # the client to close the connection, so only the client's read timeout
  # can end the client's wait.
  property? withholds_acceptance = false
  property accepted_reply = "250 OK queued\r\n"
  # `nil` closes the connection in place of answering QUIT.
  property quit_reply : String? = "221 Bye\r\n"

  @server : TCPServer
  @finished = Channel(Nil).new(1)
  # One value per ended conversation; no example holds this many.
  @conversation_ended = Channel(Nil).new(64)
  @active_client : TCPSocket? = nil
  # Orders a stop against the serving fiber's registration of a new client,
  # so a client accepted on one thread as the server stops on another is
  # closed by one side or the other.
  @lock = Mutex.new
  @is_stopping = false

  # Runs in the serving fiber between accepting a client and registering it,
  # so a spec can land a stop exactly there.
  property before_registering_client : Proc(Nil)? = nil

  def initialize
    @server = TCPServer.new("127.0.0.1", 0)
    @port = @server.local_address.port.to_u16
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

  # Waits until *count* conversations have ended in all (each client hung
  # up, or the server's own 2 s read timeout ended it), so `received` holds
  # every byte those clients sent, a command written just before a hang-up
  # included; fails after `CLOSE_WAIT`.
  def wait_for_conversation_to_end(count : UInt8 = 1_u8) : Nil
    give_up_at = Time.instant + CLOSE_WAIT
    count.times do
      select
      when @conversation_ended.receive
      when timeout(give_up_at - Time.instant)
        fail "#{count} SMTP conversation(s) did not end within #{CLOSE_WAIT.total_seconds.to_i} s"
      end
    end
  end

  # Closes the listening socket and waits for the serving fiber to finish;
  # fails, naming the port, when it is still serving `CLOSE_WAIT` later. The
  # fake server's own 2 s read timeout ends a conversation the client
  # abandoned, so a healthy close finishes within about 2 s.
  def close : Nil
    return if close_and_wait_for_serving_to_end
    fail "the recording SMTP server on port #{port} was still serving #{CLOSE_WAIT.total_seconds.to_i} s after close"
  end

  # Closes the listening socket and waits up to `CLOSE_WAIT` for the serving
  # fiber to finish. Returns whether it finished.
  def close_and_wait_for_serving_to_end : Bool
    @server.close
    wait_for_serving_to_end
  end

  # Closes the listening socket and the connection being served, so the
  # serving fiber ends now instead of running on into the next example;
  # waits up to `CLOSE_WAIT` for it. Returns whether it finished.
  def stop_serving : Bool
    close_listener_and_client
    wait_for_serving_to_end
  end

  # Closes the listening socket and the connection being served, without
  # waiting. A client accepted but not yet registered is closed by the
  # serving fiber instead, before any greeting.
  def close_listener_and_client : Nil
    @server.close
    @lock.synchronize do
      @is_stopping = true
      @active_client.try &.close
    end
  end

  private def wait_for_serving_to_end : Bool
    select
    when @finished.receive
      true
    when timeout(CLOSE_WAIT)
      false
    end
  end

  private def serve : Nil
    while client = @server.accept?
      @connection_count += 1
      before_registering_client.try &.call
      is_stopping = @lock.synchronize do
        @active_client = client unless @is_stopping
        @is_stopping
      end
      begin
        converse(client) unless is_stopping
      rescue IO::Error
      ensure
        @lock.synchronize { @active_client = nil }
        client.close
        @conversation_ended.send(nil)
      end
    end
  rescue IO::Error
  ensure
    @has_stopped_serving = true
    @finished.send(nil)
  end

  private def converse(client : TCPSocket) : Nil
    client.read_timeout = 2.seconds
    answer(client, greeting)
    list_of_greetings_sent << greeting
    client.close_write if closes_after_greeting?
    is_reading_message = false
    while line = client.gets(chomp: false)
      received << line
      if is_reading_message
        next unless line == ".\r\n"
        is_reading_message = false
        if withholds_acceptance?
          # Leave the client time to expire its own two-second deadline.
          client.read_timeout = 5.seconds
          next
        end
        sleep(acceptance_delay) unless acceptance_delay.zero?
        answer(client, accepted_reply)
      elsif line.starts_with?("EHLO")
        answer(client, ehlo_reply)
      elsif line.starts_with?("MAIL FROM:")
        answer(client, mail_reply)
      elsif line.starts_with?("RCPT TO:")
        sleep(rcpt_delay) unless rcpt_delay.zero?
        answer(client, rcpt_reply)
      elsif line == "DATA\r\n"
        is_reading_message = true
        answer(client, data_reply)
      elsif line == "QUIT\r\n"
        sleep(quit_delay) unless quit_delay.zero?
        reply = quit_reply
        break unless reply
        answer(client, reply)
        break
      else
        answer(client, "500 Unrecognized\r\n")
      end
    end
  end

  private def answer(client : TCPSocket, reply : String) : Nil
    client << reply
    client.flush
    client.close_write unless reply.empty? || reply.ends_with?('\n')
  end
end

# Yields a recording server and closes it afterward. When the block fails,
# the server stops serving at once (its client connection is closed too),
# and the block's failure is the one reported.
private def with_recording_server(&)
  server = RecordingSMTPServer.new
  begin
    yield server
  rescue failure
    server.stop_serving
    raise failure
  end
  server.close
end

private def adapter_for(server : RecordingSMTPServer, **options) : Amber::Mailer::SMTPAdapter
  Amber::Mailer::SMTPAdapter.new(**{host: "127.0.0.1", port: server.port.to_i32, use_tls: false, read_timeout: 2.seconds}.merge(options))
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

      list_of_envelope_recipients = server.list_of_commands.select(&.starts_with?("RCPT TO:<")).map(&.lchop("RCPT TO:<").rchop(">"))
      list_of_envelope_recipients.should eq(["alice@example.com", "bob@example.com", "carol@example.com", "dave@example.com"])
      header_block = server.message.split("\r\n\r\n", 2).first
      header_block.should contain("To: Alice Smith <alice@example.com>, bob@example.com\r\n")
      header_block.should contain(%(Cc: "Jones, Carol" <carol@example.com>\r\n))
      # Check the generated ID separately because it shares the sender domain.
      list_of_lines = header_block.split("\r\n")
      list_of_ids = list_of_lines.select(&.starts_with?("Message-ID: "))
      list_of_ids.size.should eq(1)
      list_of_ids.first.matches?(/\AMessage-ID: <[0-9a-f]{32}@example\.com>\z/).should be_true
      list_of_lines.reject(&.starts_with?("Message-ID: ")).join("\r\n").scan(/[A-Za-z0-9.]+@example\.com/).map(&.[0]).uniq!.sort!.should eq(["alice@example.com", "app@example.com", "bob@example.com", "carol@example.com"])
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

private def configured_smtp_adapter(server : RecordingSMTPServer) : Amber::Mailer::DeliveryAdapter
  settings = Amber::Configuration::MailerConfig.from_yaml(<<-YAML)
    adapter: smtp
    smtp:
      host: 127.0.0.1
      port: #{server.port}
      use_tls: false
      read_timeout: 0.25
      data_termination_timeout: 2
    YAML
  Amber::Mailer::Configuration.from_settings(settings).build_adapter
end

describe "SMTP reply deadlines from MailerConfig" do
  it "delivers through the socket with all four timeouts at the one-day maximum" do
    with_recording_server do |server|
      settings = Amber::Configuration::MailerConfig.from_yaml(<<-YAML)
        adapter: smtp
        smtp:
          host: 127.0.0.1
          port: #{server.port}
          use_tls: false
          connect_timeout: 86400
          read_timeout: 86400
          write_timeout: 86400
          data_termination_timeout: 86400
        YAML
      adapter = Amber::Mailer::Configuration.from_settings(settings).build_adapter
      fail "Expected SMTP adapter" unless adapter.is_a?(Amber::Mailer::SMTPAdapter)
      adapter.connect_timeout.should eq 1.day
      adapter.read_timeout.should eq 1.day
      adapter.write_timeout.should eq 1.day
      adapter.data_termination_timeout.should eq 1.day
      result = adapter.deliver(plain_email)
      result.error.should be_nil
      result.is_successful.should be_true
      server.wait_for_conversation_to_end
      server.received.to_s.should end_with("\r\n.\r\nQUIT\r\n")
    end
  end

  it "accepts a one-second DATA reply with a two-second deadline and restores the QUIT deadline" do
    with_recording_server do |server|
      server.acceptance_delay = 1.second
      server.quit_delay = 2.seconds
      adapter = configured_smtp_adapter(server)
      elapsed = Time.measure do
        result = adapter.deliver(plain_email)
        result.error.should be_nil
        result.is_successful.should be_true
      end
      elapsed.should be >= 1.second
      elapsed.should be < 2.5.seconds # Twice the 1 s acceptance delay plus the 250 ms QUIT read_timeout.
      server.wait_for_conversation_to_end
      server.received.to_s.should end_with("\r\n.\r\nQUIT\r\n")
      server.received.size.should be < 4096
    end
  end

  it "reports a read timeout after two seconds of silence at the final dot" do
    with_recording_server do |server|
      server.withholds_acceptance = true
      adapter = configured_smtp_adapter(server)
      elapsed = Time.measure do
        result = adapter.deliver(plain_email)
        result.is_successful.should be_false
        result.error.should eq("SMTP connection error: Read timed out")
      end
      elapsed.should be >= 1.9.seconds
      elapsed.should be < 4.seconds # Twice data_termination_timeout, before the peer closes at 5 s.
      server.wait_for_conversation_to_end
      server.received.to_s.should end_with("\r\n.\r\n")
    end
  end

  it "ends a slow RCPT at the ordinary read timeout before DATA" do
    with_recording_server do |server|
      server.rcpt_delay = 1.second
      adapter = configured_smtp_adapter(server)
      elapsed = Time.measure do
        result = adapter.deliver(plain_email)
        result.is_successful.should be_false
        result.error.should eq("SMTP connection error: Read timed out")
      end
      elapsed.should be < server.rcpt_delay # Four times read_timeout.
      server.wait_for_conversation_to_end
      server.received.to_s.should end_with("RCPT TO:<alice@example.com>\r\n")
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

  {
    {"the greeting", ->(server : RecordingSMTPServer, cut : String) { server.greeting = cut }, 220, ""},
    {"the reply to EHLO", ->(server : RecordingSMTPServer, cut : String) { server.ehlo_reply = cut }, 250, "EHLO localhost\r\n"},
    {"the reply to MAIL FROM", ->(server : RecordingSMTPServer, cut : String) { server.mail_reply = cut }, 250, "MAIL FROM:<app@example.com>\r\n"},
    {"the reply to RCPT TO", ->(server : RecordingSMTPServer, cut : String) { server.rcpt_reply = cut }, 250, "RCPT TO:<alice@example.com>\r\n"},
    {"the reply to DATA", ->(server : RecordingSMTPServer, cut : String) { server.data_reply = cut }, 354, "DATA\r\n"},
    {"the reply to the final dot", ->(server : RecordingSMTPServer, cut : String) { server.accepted_reply = cut }, 250, "\r\n.\r\n"},
  }.each do |reply_name, set_reply, code, last_command|
    {"#{code}", "#{code} 2.0.0 Que", "#{code} OK\r", "#{code}-first\r\n#{code} la"}.each do |cut|
      it "fails and sends nothing more when the connection closes inside #{reply_name}, after #{cut.inspect}" do
        with_recording_server do |server|
          set_reply.call(server, cut)

          result = adapter_for(server).deliver(plain_email)

          result.error.should eq("SMTP server closed connection unexpectedly")
          result.is_successful.should be_false
          server.wait_for_conversation_to_end
          server.received.to_s.should end_with(last_command)
          server.received.empty?.should eq(last_command.empty?)
        end
      end
    end
  end

  it "counts the delivery as successful when the reply to QUIT is cut off" do
    with_recording_server do |server|
      server.quit_reply = "221 By"

      adapter_for(server).deliver(plain_email).is_successful.should be_true
    end
  end

  it "names the closed connection for a cut line of 4095 bytes, and the limit for one of 4096" do
    {4095 => "SMTP server closed connection unexpectedly", 4096 => "SMTP reply line is longer than 4096 bytes"}.each do |bytes, error|
      with_recording_server do |server|
        server.accepted_reply = "250 " + "x" * (bytes - 4)

        adapter_for(server).deliver(plain_email).error.should eq(error)
      end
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

  it "fails when the server refuses the message after the DATA terminator, and sends no QUIT" do
    {"554 Transaction failed\r\n", "451 Try again later\r\n"}.each do |refusal|
      with_recording_server do |server|
        server.accepted_reply = refusal

        result = adapter_for(server).deliver(plain_email)

        result.is_successful.should be_false
        result.error.should eq("Expected SMTP response 250, got: #{refusal.strip}")
        server.wait_for_conversation_to_end
        server.received.to_s.should end_with("\r\n.\r\n")
      end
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

describe Amber::Mailer::SMTPAdapter do
  describe "#deliver" do
    it "traces the shortest sender and EHLO command" do
      with_recording_server do |server|
        adapter_for(server, helo_domain: "a").deliver(plain_email(from: "a@b")).is_successful.should be_true
        server.list_of_commands.first.should eq("EHLO a")
        server.list_of_commands.should contain("MAIL FROM:<a@b>")
      end
    end

    context "at the boundary: RFC 5321 sections 4.2 and 4.5.3" do
      it "sends the longest domain and recipient in complete commands" do
        label = "x" * 63
        domain = "#{label}.#{label}.#{label}.#{label}"
        address = "#{"a" * 64}@#{label}.#{label}.#{"b" * 61}"
        with_recording_server do |server|
          result = adapter_for(server, helo_domain: domain).deliver(plain_email(to: [address]))
          result.is_successful.should be_true
          server.list_of_commands.first.should eq("EHLO #{domain}")
          command = "RCPT TO:<#{address}>\r\n"
          command.bytesize.should eq(266)
          server.received.to_s.should contain(command)
        end
      end

      # Sending both on the wire needs TLS; smtp_adapter_spec.cr covers that.
      it "passes a 9213-byte username and password through the line size check" do
        username = "u" * 9213
        password = "p" * 9213
        {username, password}.each do |credential|
          Base64.strict_encode(credential).bytesize.should eq(12284)
        end
        with_recording_server do |server|
          result = adapter_for(server, username: username, password: password).deliver(plain_email)
          result.error.should eq("Email was not sent: SMTP authentication requires TLS")
          server.connection_count.should eq(0)
        end
      end

      it "accepts 200 and 559 as valid codes before checking the expected reply" do
        with_recording_server do |server|
          server.greeting = "200 ok\r\n"
          adapter_for(server).deliver(plain_email).error.should eq("Expected SMTP response 220, got: 200 ok")
        end
        with_recording_server do |server|
          server.rcpt_reply = "559 no\r\n"
          adapter_for(server).deliver(plain_email).error.should eq("Expected SMTP response 250, got: 559 no")
        end
      end

      it "accepts the final allowed line and byte of a reply" do
        {"250\n", "250 " + "x" * 4091 + "\n", "250-more\r\n" * 255 + "250 OK\r\n"}.each do |reply|
          with_recording_server do |server|
            server.ehlo_reply = reply
            adapter_for(server).deliver(plain_email).is_successful.should be_true
            server.list_of_commands.should contain("MAIL FROM:<app@example.com>")
          end
        end
      end

      it "waits for DATA acceptance inside a 1 second timeout" do
        with_recording_server do |server|
          # The 1 s DATA termination timeout is four times the 250 ms delay (the
          # spec-waits-on-events rule asks for at least twice), so a loaded
          # runner has 750 ms of slack before the acceptance would miss it.
          server.acceptance_delay = 250.milliseconds
          elapsed = Time.measure do
            result = adapter_for(server, data_termination_timeout: 1.second).deliver(plain_email)
            result.error.should be_nil
            result.is_successful.should be_true
          end
          elapsed.should be >= server.acceptance_delay
          server.received.to_s.should end_with(".\r\nQUIT\r\n")
        end
      end
    end

    context "just past the boundary: malformed or oversized replies and commands" do
      it "rejects the domain or credential before opening a socket" do
        label = "x" * 63
        {"", label + "a", "#{label}.#{label}.#{label}.#{"a" * 62}.b"}.each do |domain|
          with_recording_server do |server|
            result = adapter_for(server, helo_domain: domain).deliver(plain_email)
            result.error.should eq("Email was not sent: HELO domain #{domain.inspect} is not a domain name or an address literal")
            server.connection_count.should eq(0)
            server.received.to_s.should eq("")
          end
        end
        {
          {"u" * 9214, "p"} => "Email was not sent: SMTP username exceeds the 12286-byte encoded line limit",
          {"u", "p" * 9214} => "Email was not sent: SMTP password exceeds the 12286-byte encoded line limit",
        }.each do |(username, password), expected|
          with_recording_server do |server|
            result = adapter_for(server, username: username, password: password).deliver(plain_email)
            result.error.should eq(expected)
            server.connection_count.should eq(0)
          end
        end
      end

      it "stops at EHLO on the first invalid reply, even if the final code is 250" do
        {
          "25\n"                          => "SMTP reply line is malformed: \"25\"",
          "199 x\n"                       => "SMTP reply line is malformed: \"199 x\"",
          "260 x\n"                       => "SMTP reply line is malformed: \"260 x\"",
          "600 x\n"                       => "SMTP reply line is malformed: \"600 x\"",
          "250-a\n550 b\n"                => "SMTP multiline reply changed code from 250 to 550",
          "550-a\n250 b\n"                => "SMTP multiline reply changed code from 550 to 250",
          "250-more\n" * 256 + "250 OK\n" => "SMTP reply has more than 256 lines",
          "250 " + "x" * 4092 + "\n"      => "SMTP reply line is longer than 4096 bytes",
        }.each do |reply, expected|
          with_recording_server do |server|
            server.ehlo_reply = reply
            result = adapter_for(server).deliver(plain_email)
            result.error.should eq(expected)
            server.list_of_commands.should eq(["EHLO localhost"])
          end
        end
      end

      it "stops at EHLO on a 560 reply, one past the highest reply code" do
        with_recording_server do |server|
          server.ehlo_reply = "560 x\n"
          result = adapter_for(server).deliver(plain_email)
          result.error.should eq("SMTP reply line is malformed: \"560 x\"")
          server.list_of_commands.should eq(["EHLO localhost"])
        end
      end

      it "stops after the DATA terminator if the acknowledgment misses the deadline" do
        with_recording_server do |server|
          # The server answers the terminator only by waiting for the
          # adapter to hang up, so the 200 ms DATA timeout is the one thing
          # that can end the wait (the server's own 5 s read timeout would
          # end it with a different error).
          server.withholds_acceptance = true
          result = adapter_for(server, data_termination_timeout: 200.milliseconds).deliver(plain_email)
          result.is_successful.should be_false
          result.error.should eq("SMTP connection error: Read timed out")
          server.wait_for_conversation_to_end
          server.received.to_s.should end_with("\r\n.\r\n")
        end
      end
    end
  end
end

# Sends QUIT on a new connection to *server* and reads the reply, so that
# conversation ends.
private def quit_conversation(server : RecordingSMTPServer) : Nil
  client = TCPSocket.new("127.0.0.1", server.port.to_i32)
  client.read_timeout = 5.seconds
  begin
    client.gets # greeting
    client << "QUIT\r\n"
    client.flush
    client.gets
  ensure
    client.close
  end
end

describe "RecordingSMTPServer, the fake server these specs use" do
  it "counts each conversation's end, so a wait for two sees both" do
    with_recording_server do |server|
      quit_conversation(server)
      quit_conversation(server)
      server.wait_for_conversation_to_end(2_u8)
      server.connection_count.should eq 2
    end
  end

  it "closes a still-open client when the example fails, so its serving fiber ends, and reports the example's own failure" do
    captured = nil
    expect_raises(Exception, "the example failed") do
      with_recording_server do |server|
        captured = server
        client = TCPSocket.new("127.0.0.1", server.port.to_i32)
        client.read_timeout = 5.seconds
        client.gets # greeting: the conversation is being served
        # Keeps the conversation alive past the server's 2 s read timeout.
        spawn do
          loop do
            client << "EHLO keepalive\r\n"
            client.flush
            sleep 500.milliseconds
          end
        rescue IO::Error
          client.close
        end
        raise "the example failed"
      end
    end
    server = captured || fail "the block never ran"
    server.has_stopped_serving?.should be_true
  end

  it "closes a client accepted just as the server stops, before greeting it, so its serving fiber ends" do
    server = RecordingSMTPServer.new
    server.before_registering_client = -> { server.close_listener_and_client }
    client = TCPSocket.new("127.0.0.1", server.port.to_i32)
    begin
      client.read_timeout = 5.seconds
      client.gets.should be_nil # end-of-stream: the greeting never came
      server.close_and_wait_for_serving_to_end.should be_true
    ensure
      client.close
    end
  end
end

# The exact bytes the client sends before the message to three distinct
# recipients, and after it.
private THREE_RECIPIENT_ENVELOPE = "EHLO localhost\r\nMAIL FROM:<app@example.com>\r\nRCPT TO:<to@example.com>\r\nRCPT TO:<cc@example.com>\r\nRCPT TO:<hidden@example.com>\r\nDATA\r\n"
private END_OF_CONVERSATION      = "\r\n\r\nBody\r\n.\r\nQUIT\r\n"

private def three_recipient_email : Amber::Mailer::Email
  plain_email(to: ["to@example.com"], cc: ["cc@example.com"], bcc: ["hidden@example.com"])
end

describe "Amber::Mailer::SMTPAdapter and the server's greeting (RFC 5321 sections 3.1 and 4.3.2)" do
  {
    {"220 alone", "220\r\n"},
    {"220 with text", "220 mail.example ESMTP ready\r\n"},
    {"220 on three lines", "220-mail.example ESMTP\r\n220-Please wait\r\n220 ready\r\n"},
  }.each do |description, greeting|
    context "at the boundary: a greeting of #{description}" do
      it "delivers with EHLO, the sender, To, Cc and Bcc in order, the message, its dot and QUIT" do
        with_recording_server do |server|
          server.greeting = greeting

          adapter_for(server).deliver(three_recipient_email).should eq Amber::Mailer::DeliveryResult.new(is_successful: true)

          server.wait_for_conversation_to_end
          server.list_of_greetings_sent.should eq [greeting]
          received = server.received.to_s
          received.should start_with(THREE_RECIPIENT_ENVELOPE)
          received.should end_with(END_OF_CONVERSATION)
          received.scan("QUIT\r\n").size.should eq 1
          server.message.should_not contain("hidden@example.com")
        end
      end
    end
  end

  {
    {"554, no service", "554 No SMTP service here\r\n", false, "Expected SMTP response 220, got: 554 No SMTP service here"},
    {"221, one past 220", "221 mail.example closing\r\n", false, "Expected SMTP response 220, got: 221 mail.example closing"},
    {"250, another success", "250 OK\r\n", false, "Expected SMTP response 220, got: 250 OK"},
    {"554 on two lines", "554-No SMTP service here\r\n554 Go away\r\n", false, "Expected SMTP response 220, got: 554-No SMTP service here\n554 Go away"},
    {"nothing before the connection closes", "", true, "SMTP server closed connection unexpectedly"},
    {"a first line whose next line never comes", "220-mail.example ESMTP\r\n", true, "SMTP server closed connection unexpectedly"},
  }.each do |description, greeting, closes_after_greeting, refusal|
    context "just past the boundary: a greeting of #{description}" do
      it "sends no command, says why, and delivers on the next connection" do
        with_recording_server do |server|
          valid_greeting = server.greeting
          server.greeting = greeting
          server.closes_after_greeting = closes_after_greeting
          adapter = adapter_for(server)

          adapter.deliver(three_recipient_email).should eq Amber::Mailer::DeliveryResult.new(is_successful: false, error: refusal)

          server.wait_for_conversation_to_end
          server.received.to_s.should eq ""

          server.greeting = valid_greeting
          server.closes_after_greeting = false
          adapter.deliver(three_recipient_email).should eq Amber::Mailer::DeliveryResult.new(is_successful: true)

          server.wait_for_conversation_to_end
          server.received.to_s.should start_with(THREE_RECIPIENT_ENVELOPE)
          server.received.to_s.should end_with(END_OF_CONVERSATION)
          server.list_of_greetings_sent.should eq [greeting, valid_greeting]
        end
      end
    end
  end
end
