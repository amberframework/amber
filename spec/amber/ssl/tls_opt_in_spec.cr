require "../../spec_helper"
require "../../support/https_app_probe"

# Runs the block with `server.ssl` and the mailer settings as given, and puts
# the previous values back afterward.
private def with_tls_settings(ssl_files : String?, mailer_adapter : String = "memory", smtp_use_tls : Bool = true, &)
  settings = Amber.settings
  mailer = settings.mailer
  original_key_file = settings.ssl_key_file
  original_cert_file = settings.ssl_cert_file
  original_adapter = mailer.adapter
  original_use_tls = mailer.smtp.use_tls
  begin
    settings.ssl_key_file = ssl_files
    settings.ssl_cert_file = ssl_files
    mailer.adapter = mailer_adapter
    mailer.smtp.use_tls = smtp_use_tls
    yield
  ensure
    settings.ssl_key_file = original_key_file
    settings.ssl_cert_file = original_cert_file
    mailer.adapter = original_adapter
    mailer.smtp.use_tls = original_use_tls
  end
end

describe "TLS as an opt-in" do
  describe "an app that does not require \"amber/tls\"" do
    it "stops at start when server.ssl is set, naming the require" do
      with_tls_settings(ssl_files: __FILE__) do
        error = expect_raises(Amber::Exceptions::TLSNotCompiledIn, %(require "amber/tls")) do
          Amber::Server.instance.check_listener_settings!
        end
        error.message.to_s.should contain "server.ssl.key_file"
      end
    end

    it "stops at start when the smtp mailer uses STARTTLS, naming the require" do
      with_tls_settings(ssl_files: nil, mailer_adapter: "smtp", smtp_use_tls: true) do
        error = expect_raises(Amber::Exceptions::TLSNotCompiledIn, %(require "amber/tls")) do
          Amber::Server.instance.check_listener_settings!
        end
        error.message.to_s.should contain "STARTTLS"
      end
    end

    it "stops at start when the smtp mailer uses implicit TLS, naming the require" do
      with_tls_settings(ssl_files: nil, mailer_adapter: "smtp", smtp_use_tls: false) do
        Amber.settings.mailer.smtp.use_implicit_tls = true
        begin
          expect_raises(Amber::Exceptions::TLSNotCompiledIn, %(require "amber/tls")) do
            Amber::Server.instance.check_listener_settings!
          end
        ensure
          Amber.settings.mailer.smtp.use_implicit_tls = false
        end
      end
    end

    it "starts with the smtp mailer when use_tls is off" do
      with_tls_settings(ssl_files: nil, mailer_adapter: "smtp", smtp_use_tls: false) do
        Amber::Server.instance.check_listener_settings!
      end
    end

    it "starts without TLS settings" do
      with_tls_settings(ssl_files: nil) do
        Amber::Server.instance.check_listener_settings!
      end
    end

    it "refuses STARTTLS when it delivers over SMTP" do
      server = TCPServer.new("127.0.0.1", 0)
      begin
        spawn(name: "smtp greeting spec server") do
          if client = server.accept?
            client << "220 spec ESMTP\r\n"
            client.flush
            client.gets
            client << "250 spec\r\n"
            client.flush
            client.gets
            client.close
          end
        end

        adapter = Amber::Mailer::SMTPAdapter.new(host: "127.0.0.1", port: server.local_address.port, use_tls: true)
        email = Amber::Mailer::Email.new(to: ["recipient@example.com"], from: "sender@example.com")
        expect_raises(Amber::Exceptions::TLSNotCompiledIn, %(require "amber/tls")) do
          adapter.deliver(email)
        end
      ensure
        server.close
      end
    end
  end

  describe "an app that requires \"amber/tls\"" do
    it "serves HTTPS over TLS 1.3 on Beryl with ALPN http/1.1, after a client whose handshake failed" do
      outcome = HTTPSAppProbe.outcome

      outcome.status.success?.should be_true, outcome.output
      outcome.value_for("compiled_in").should eq "true"
      outcome.value_for("context").should eq "Beryl::TLS::Context::Server"
      outcome.value_for("tls_version").should eq "TLSv1.3"
      outcome.value_for("alpn").should eq "http/1.1"
      outcome.value_for("status").should eq "200"
      outcome.value_for("body").should eq "served over TLS"
    end

    it "negotiates AES-128-GCM with X25519MLKEM768 and builds the context from server.ssl's TLS settings" do
      outcome = HTTPSAppProbe.outcome

      outcome.value_for("cipher_suite").should eq("TLS_AES_128_GCM_SHA256"), outcome.output
      outcome.value_for("group").should eq "X25519MLKEM768"
      outcome.value_for("default_cipher_suites").to_s.split(",").first.should eq "TLS_AES_128_GCM_SHA256"
      outcome.value_for("default_groups").should eq "X25519MLKEM768,X25519,Secp256r1"
      outcome.value_for("default_session_ticket_count").should eq "1"
      outcome.value_for("default_alpn").should eq "h2,http/1.1"
      outcome.value_for("configured_cipher_suites").should eq "TLS_CHACHA20_POLY1305_SHA256"
      outcome.value_for("configured_groups").should eq "Secp256r1"
      outcome.value_for("configured_session_ticket_count").should eq "0"
      outcome.value_for("positional_alpn").should eq "http/1.1"
    end

    it "refuses a client that offers only TLS 1.2" do
      outcome = HTTPSAppProbe.outcome

      outcome.value_for("tls_1_2_client").should eq("alert"), outcome.output
    end

    it "gives a connection slot back when a handshake fails" do
      HTTPSAppProbe.outcome.value_for("after_failed_handshake").should eq("served after a failed handshake")
    end

    it "closes a client that trickles its TLS request record a byte at a time at the head deadline, and frees its slot" do
      outcome = HTTPSAppProbe.outcome

      outcome.value_for("tls_slow_head").should eq("closed"), outcome.output
      (outcome.value_for("tls_slow_head_seconds") || "unreported").to_f?.should_not be_nil
      (outcome.value_for("tls_slow_head_seconds") || "99").to_f.should be < 2.5
      outcome.value_for("after_tls_slow_head").should eq("served after a slow head")
    end

    it "raises in the app, never handing it a truncated body, when the body deadline ends a TLS read" do
      HTTPSAppProbe.outcome.value_for("tls_truncated_body").should eq("raised HTTP::Server::ClientError")
    end

    it "listens with the backlog it is given" do
      backlog = HTTPSAppProbe.outcome.value_for("listen_backlog")
      backlog.should eq("77")
    end

    it "delivers mail over STARTTLS and implicit TLS, verifying the server's chain and name" do
      outcome = HTTPSAppProbe.outcome

      outcome.value_for("starttls").should eq("delivered"), outcome.output
      outcome.value_for("starttls_body_seen").should eq "true"
      outcome.value_for("implicit_tls").should eq("delivered"), outcome.output
      outcome.value_for("implicit_tls_body_seen").should eq "true"
      outcome.value_for("untrusted_root").to_s.should contain "did not verify"
    end

    it "fails delivery to a mail server that offers only TLS 1.2, naming the TLS 1.3 requirement" do
      outcome = HTTPSAppProbe.outcome

      {"tls_1_2_server_hello", "tls_1_2_alert"}.each do |key|
        error = outcome.value_for(key).to_s
        error.should contain(Amber::TLS::TLS_1_3_REQUIREMENT), outcome.output
      end
    end

    it "serves and delivers on Beryl when built with the removed -Duse_openssl" do
      outcome = HTTPSAppProbe.outcome("-Duse_openssl")

      outcome.status.success?.should be_true, outcome.output
      outcome.value_for("context").should eq "Beryl::TLS::Context::Server"
      outcome.value_for("tls_version").should eq "TLSv1.3"
      outcome.value_for("alpn").should eq "http/1.1"
      outcome.value_for("status").should eq "200"
      outcome.value_for("starttls").should eq("delivered"), outcome.output
      outcome.value_for("implicit_tls").should eq("delivered"), outcome.output
      outcome.value_for("tls_1_2_server_hello").to_s.should contain(Amber::TLS::TLS_1_3_REQUIREMENT)
    end
  end
end

# A STARTTLS conversation from the greeting to the server's answer *reply*.
private def lines_up_to_starttls(reply : String? = nil) : Array(String)
  list_of_lines = [
    "clear server: 220 recording ESMTP\r\n",
    "clear client: EHLO localhost\r\n",
    "clear server: 250-recording\r\n",
    "clear server: 250 STARTTLS\r\n",
    "clear client: STARTTLS\r\n",
  ]
  list_of_lines << "clear server: #{reply}" if reply
  list_of_lines
end

# A whole STARTTLS delivery, in order.
private LIST_OF_LINES_OF_A_STARTTLS_DELIVERY = lines_up_to_starttls("220 ready\r\n") + [
  "TLS client: EHLO localhost\r\n",
  "TLS server: 250 recording\r\n",
  "TLS client: MAIL FROM:<sender@example.com>\r\n",
  "TLS server: 250 ok\r\n",
  "TLS client: RCPT TO:<recipient@example.com>\r\n",
  "TLS server: 250 ok\r\n",
  "TLS client: DATA\r\n",
  "TLS server: 354 go on\r\n",
  "TLS client: recorded body\r\n.\r\n",
  "TLS server: 250 queued\r\n",
  "TLS client: QUIT\r\n",
  "TLS server: 221 bye\r\n",
]

describe "Mail over STARTTLS, line by line (RFC 3207 section 4)" do
  {
    {"starttls_refused", "the server answers STARTTLS with 454", "Expected SMTP response 220, got: 454 TLS not available", lines_up_to_starttls("454 TLS not available\r\n")},
    {"starttls_wrong_success", "the server answers STARTTLS with 250", "Expected SMTP response 220, got: 250 ready", lines_up_to_starttls("250 ready\r\n")},
    {"starttls_closed", "the server closes the connection after STARTTLS", "SMTP server closed connection unexpectedly", lines_up_to_starttls},
    {"starttls_untrusted_root", "the certificate chain ends at a root the client does not trust", "SMTP TLS with localhost failed: the certificate chain did not verify: no path from CN=localhost to a trust anchor passed every check", lines_up_to_starttls("220 ready\r\n") << "TLS handshake failed"},
    {"starttls_mismatched_host", "the certificate names another host", "SMTP TLS with 0.0.0.0 failed: the certificate chain did not verify: no subject alternative name of the leaf matches 0.0.0.0", lines_up_to_starttls("220 ready\r\n") << "TLS handshake failed"},
  }.each do |name, description, refusal, list_of_lines|
    context "just past the boundary: #{description}" do
      it "reports the reason and sends no envelope" do
        outcome = HTTPSAppProbe.outcome

        outcome.value_for(name).should eq refusal
        outcome.lines_for(name).should eq list_of_lines
      end
    end

    context "at the boundary: the same server with valid settings after #{description}" do
      it "sends EHLO, STARTTLS, a second EHLO inside TLS and then the envelope" do
        outcome = HTTPSAppProbe.outcome

        outcome.value_for("#{name}_then_valid").should eq "delivered"
        outcome.lines_for("#{name}_then_valid").should eq LIST_OF_LINES_OF_A_STARTTLS_DELIVERY
      end
    end
  end
end
