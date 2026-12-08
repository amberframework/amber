require "../../spec_helper"

# Uses only the API that exists before the fix, so the same file runs on the
# base (where each example fails) and on the fix (where each passes).
private def mime_or_refusal(email : Amber::Mailer::Email) : String
  email.to_mime
rescue ex
  "REFUSED: #{ex.class}"
end

private def scripted_server(ehlo_reply : String, quit_reply : String, commands : Array(String)) : {TCPServer, Channel(Nil)}
  server = TCPServer.new("127.0.0.1", 0)
  done = Channel(Nil).new(1)
  spawn do
    begin
      if client = server.accept?
        client.read_timeout = 2.seconds
        client << "220 ready\r\n"
        client.flush
        in_data = false
        while line = client.gets
          if in_data
            next unless line == "."
            in_data = false
            client << "250 OK\r\n"
          else
            commands << line
            if line.starts_with?("EHLO")
              client << ehlo_reply
            elsif line == "DATA"
              in_data = true
              client << "354 Go\r\n"
            elsif line == "QUIT"
              client << quit_reply
              client.flush
              break
            else
              client << "250 OK\r\n"
            end
          end
          client.flush
        end
        client.close
      end
    rescue IO::Error
    ensure
      server.close
      done.send(nil)
    end
  end
  {server, done}
end

describe "Amber::Mailer message integrity" do
  it "keeps a line break in the subject from adding a header" do
    email = Amber::Mailer::Email.new(to: ["victim@example.com"], from: "app@example.com", subject: "Hello\r\nBcc: attacker@evil.example", text_body: "Body")

    mime_or_refusal(email).should_not contain("\r\nBcc: attacker@evil.example\r\n")
  end

  it "keeps a line break in a custom header from adding a header" do
    email = Amber::Mailer::Email.new(to: ["victim@example.com"], from: "app@example.com", subject: "Hello", text_body: "Body", headers: {"X-Campaign" => "launch\r\nBcc: attacker@evil.example"})

    mime_or_refusal(email).should_not contain("\r\nBcc: attacker@evil.example\r\n")
  end

  it "encodes an equals sign under quoted-printable" do
    email = Amber::Mailer::Email.new(to: ["alice@example.com"], from: "app@example.com", subject: "Reset", html_body: %(<a href="https://example.com/reset?token=4142&id=20">Reset</a>))

    mime = email.to_mime

    mime.should contain("Content-Transfer-Encoding: quoted-printable")
    mime.should contain("token=3D4142&id=3D20")
  end

  it "keeps a line break in a recipient from adding an SMTP command" do
    commands = [] of String
    server, done = scripted_server("250 OK\r\n", "221 Bye\r\n", commands)
    email = Amber::Mailer::Email.new(to: ["victim@example.com>\r\nRCPT TO:<attacker@evil.example"], from: "app@example.com", subject: "Hi", text_body: "Test")

    Amber::Mailer::SMTPAdapter.new(host: "127.0.0.1", port: server.local_address.port, use_tls: false).deliver(email)
    server.close
    done.receive

    commands.count(&.starts_with?("RCPT TO:")).should be <= 1
    commands.should_not contain("RCPT TO:<attacker@evil.example>")
  end

  it "accepts a reply that is three digits alone" do
    commands = [] of String
    server, done = scripted_server("250\r\n", "221 Bye\r\n", commands)
    email = Amber::Mailer::Email.new(to: ["a@example.com"], from: "b@example.com", text_body: "Hi")

    result = Amber::Mailer::SMTPAdapter.new(host: "127.0.0.1", port: server.local_address.port, use_tls: false).deliver(email)
    server.close
    done.receive

    result.is_successful.should be_true
  end

  it "counts an accepted message as delivered when QUIT is refused" do
    commands = [] of String
    server, done = scripted_server("250 OK\r\n", "421 Shutting down\r\n", commands)
    email = Amber::Mailer::Email.new(to: ["a@example.com"], from: "b@example.com", text_body: "Hi")

    result = Amber::Mailer::SMTPAdapter.new(host: "127.0.0.1", port: server.local_address.port, use_tls: false).deliver(email)
    server.close
    done.receive

    result.is_successful.should be_true
  end
end
