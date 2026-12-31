require "../../spec_helper"
require "../../support/https_app_probe"
require "../../support/tls_delivery_steps"

private RSS_GROWTH_LIMIT = 16_777_216_u64

private def allocation_failure(key : String, bytes : UInt64, ceiling : UInt64) : String?
  "#{key}=#{bytes} is over its ceiling of #{ceiling} bytes" if bytes > ceiling
end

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

    it "serves HTTP/1.1 and delivers mail on the selected OpenSSL backend" do
      outcome = HTTPSAppProbe.outcome("-Duse_openssl")
      outcome.status.success?.should be_true, outcome.output
      outcome.value_for("compiled_in").should eq "true"
      outcome.value_for("context").should eq "Amber::TLS::OpenSSLBackend::ServerContext"
      outcome.value_for("tls_version").should eq "TLSv1.3"
      outcome.value_for("alpn").should eq "http/1.1"
      outcome.value_for("status").should eq "200"
      outcome.value_for("body").should eq "served over TLS"
      outcome.value_for("starttls").should eq "delivered"
      outcome.value_for("implicit_tls").should eq "delivered"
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

# What stops startup in each build. The two files hold the text "not a PEM file".
# The words OpenSSL gives inside the parentheses differ between its versions.
private REFUSED_STARTUPS = {
  "defaults" => {
    "cert_file" => "server.ssl.cert_file cannot be used: DIRECTORY/unusable.pem (a certified key needs at least its leaf certificate)",
    "key_file"  => "server.ssl.key_file cannot be used: DIRECTORY/unusable.pem (no PRIVATE KEY, EC PRIVATE KEY or RSA PRIVATE KEY block)",
  },
  "fallback" => {
    "cert_file" => /\Aserver\.ssl\.cert_file cannot be used: DIRECTORY\/unusable\.pem \(SSL_CTX_use_certificate_chain_file: [^\s)][^)]*\)\z/,
    "key_file"  => /\Aserver\.ssl\.key_file cannot be used: DIRECTORY\/unusable\.pem \(SSL_CTX_use_PrivateKey_file: [^\s)][^)]*\)\z/,
    # The certificate holds a P-256 key. OpenSSL refuses the first key while loading it, the second only when asked.
    "other_ec_key"  => /\Aserver\.ssl\.key_file cannot be used: DIRECTORY\/other_ec_key\.pem \(SSL_CTX_use_PrivateKey_file: [^\s)][^)]*\)\z/,
    "other_rsa_key" => /\Aserver\.ssl\.key_file cannot be used: DIRECTORY\/other_rsa_key\.pem \(SSL_CTX_check_private_key: [^\s)][^)]*\)\z/,
    "group"         => "OpenSSL cannot apply server.ssl.key_exchange_groups: amber_test_group. Name groups this OpenSSL supports, such as x25519 and secp256r1, or drop -Duse_openssl.",
  },
}

# The parent must report exactly *message*, exit with 1, start no jobs and leave no process behind.
private def expect_refused_startup(outcome : HTTPSAppProbe::Outcome, count : UInt8, mode : String, message : String | Regex) : Nil
  key = "cluster_#{count}_#{mode}"
  error_class, _, reported_message = outcome.value_for("#{key}_error").to_s.partition(": ")
  error_class.should eq("Amber::Exceptions::ConfigurationError"), outcome.output
  if message.is_a?(Regex)
    reported_message.should match(message)
  else
    reported_message.should eq message
  end
  outcome.value_for("#{key}_exit").should eq "1"
  outcome.value_for("#{key}_jobs").should eq "false"
  outcome.value_for("#{key}_workers").should eq "0"
  outcome.value_for("#{key}_empty").should eq "true"
end

describe "TLS backend and version policy" do
  {"defaults" => {"", Amber::TLS::BERYL_POLICY}, "fallback" => {"-Duse_openssl", Amber::TLS::FALLBACK_POLICY}}.each do |build, choice|
    flags, policy = choice
    context build do
      it "accepts only TLS 1.3 for HTTPS and also TLS 1.2 for fallback mail" do
        {0x0302_u16, 0x0303_u16, 0x0304_u16, 0x0305_u16}.each do |version|
          version.in?(policy.listener_minimum..policy.maximum).should eq(version == 0x0304), "listener #{build} #{version}"
          allowed = version == 0x0304 || (build == "fallback" && version == 0x0303)
          version.in?(policy.mail_minimum..policy.maximum).should eq(allowed), "mail #{build} #{version}"
        end
      end

      describe "SMTP delivery across a TLS disconnect" do
        TLS_DELIVERY_STEPS.each do |step|
          it step[:rule] do
            outcome = HTTPSAppProbe.outcome(flags)
            label = "mail_#{step[:step]}"
            failure = outcome.value_for("mail_failure") || fail(outcome.output)
            kind, _, reason = failure.partition(": ")
            kind.should eq(build == "fallback" ? "OpenSSL::SSL::Error" : "Beryl::TLS::ConnectionClosed")
            outcome.value_for(label).should eq(step[:accepted] ? "delivered" : "SMTP connection error: #{reason}"), outcome.output
            last = LIST_OF_LINES_OF_A_STARTTLS_DELIVERY.index(step[:last]) || fail("unknown transcript step")
            outcome.lines_for(label).should eq LIST_OF_LINES_OF_A_STARTTLS_DELIVERY[0..last]
            outcome.value_for("#{label}_state").should eq "true,true"
          end
        end
      end

      describe "WebSocket sends" do
        {false, true}.each do |fail_send|
          failure = build == "fallback" ? "OpenSSL::SSL::Error" : "Beryl::TLS::ConnectionClosed"
          expected = fail_send ? failure : "none"

          it "calls on_reconnect once and releases the registration after replay (flush error: #{expected})" do
            outcome = HTTPSAppProbe.outcome(flags)
            label = "replay_#{fail_send}"
            outcome.value_for("#{label}_frame").should eq("missed"), outcome.output
            outcome.value_for("#{label}_flush").should eq "1,#{expected}"
            outcome.output.lines.select(&.starts_with?("/#{label}_callback=")).should eq ["/#{label}_callback=true,false,false,false,false"]
            outcome.output.lines.select(&.starts_with?("/#{label}_disconnect=")).should eq ["/#{label}_disconnect=false,false,false,false,1"]
            outcome.value_for("#{label}_cleanup").should eq "true,true"
          end

          it "reports only the refused join and keeps the first subscription until cleanup (flush error: #{expected})" do
            outcome = HTTPSAppProbe.outcome(flags)
            label = "refusal_#{fail_send}"
            outcome.value_for("#{label}_before").should eq("true,true,false,true"), outcome.output
            outcome.value_for("#{label}_frame").should eq %({"event":"join_refused","topic":"private_room:lobby"})
            outcome.value_for("#{label}_flush").should eq "1,#{expected}"
            outcome.value_for("#{label}_errors").should eq "channel_join,Amber::WebSockets::JoinRefused,Private room"
            outcome.value_for("#{label}_after").should eq "true,true,false,true"
            outcome.value_for("#{label}_cleanup").should eq "false,false,false,false,1,true,true,#{expected}"
          end
        end
      end

      describe "#check_listener_settings!" do
        it "allows plain HTTP without reading any TLS setting" do
          HTTPSAppProbe.outcome(flags).value_for("http_only").should eq "accepted"
        end

        context "at the boundary: usable files with one process and with two" do
          {1_u8 => "0 served by the parent, jobs running: true", 2_u8 => "2 served by a worker, jobs running: true"}.each do |count, expected|
            it "serves a verified HTTPS request with process_count #{count}" do
              outcome = HTTPSAppProbe.outcome(flags)
              workers, _, answer = expected.partition(' ')
              outcome.value_for("cluster_#{count}_valid_answer").should eq("200 #{answer}"), outcome.output
              outcome.value_for("cluster_#{count}_valid_workers").should eq workers
            end
          end
        end

        context "just past the boundary: a certificate, key or group the backend cannot use" do
          REFUSED_STARTUPS[build].each do |mode, message|
            {1_u8, 2_u8}.each do |count|
              it "exits before starting jobs or workers for an unusable #{mode} with process_count #{count}" do
                outcome = HTTPSAppProbe.outcome(flags)
                outcome.value_for("cluster_#{count}_#{mode}_exit").should_not eq("0"), outcome.output
                expect_refused_startup(outcome, count, mode, message)
              end
            end
          end
        end
      end

      # collar: none, start takes no value. The settings it refuses have their boundaries above.
      describe "#start" do
        it "refuses a missing certificate before starting jobs when a program calls it directly" do
          outcome = HTTPSAppProbe.outcome(flags)
          outcome.value_for("direct_start").to_s.should match(/\AAmber::Exceptions::ConfigurationError: server\.ssl\.cert_file cannot be used: absent\.pem \([^\s)].*\)\z/), outcome.output
          outcome.value_for("direct_start_jobs").should eq "false"
        end
      end

      describe ".check_listener_settings!" do
        it "reports a refused preference ahead of two missing files" do
          outcome = HTTPSAppProbe.outcome(flags)
          {"check_tickets", "check_tickets_and_missing_files"}.each do |key|
            outcome.value_for(key).should eq "server.ssl.session_ticket_count must be between 0 and 16, got 17"
          end
        end

        context "at the boundary: both files set and readable" do
          it "accepts the settings each refused case starts from" do
            HTTPSAppProbe.outcome(flags).value_for("check_valid").should eq "accepted"
          end
        end

        context "just past the boundary: one file not set" do
          {"key_file", "cert_file"}.each do |setting|
            it "asks for both files when #{setting} is not set" do
              outcome = HTTPSAppProbe.outcome(flags)
              outcome.value_for("check_no_#{setting}").should_not eq "accepted"
              outcome.value_for("check_no_#{setting}").should eq "server.ssl needs both key_file and cert_file"
            end
          end
        end
      end

      describe ".unusable_file" do
        it "names the setting and the path" do
          HTTPSAppProbe.outcome(flags).value_for("check_missing_key_file").to_s.should match(/\Aserver\.ssl\.key_file cannot be used: absent\.pem \([^\s)].*\)\z/)
        end

        context "at the boundary: files that exist" do
          it "reports nothing" do
            HTTPSAppProbe.outcome(flags).value_for("check_valid").should eq "accepted"
          end
        end

        context "just past the boundary: a file that is gone" do
          {"key_file", "cert_file"}.each do |setting|
            it "adds the reason to #{setting}" do
              refusal = HTTPSAppProbe.outcome(flags).value_for("check_missing_#{setting}").to_s
              refusal.should_not eq "accepted"
              refusal.should match /\Aserver\.ssl\.#{setting} cannot be used: absent\.pem \([^\s)].*\)\z/
            end
          end
        end
      end

      describe ".bind_listener" do
        it "closes the TCP listener and keeps the original error when the server refuses it" do
          outcome = HTTPSAppProbe.outcome(flags)
          outcome.value_for("refused_bind").should eq("HTTPServerThatRefusesListener::Refusal: listener refused,true"), outcome.output
          outcome.value_for("port_0_closed").should eq "false"
        end

        context "at the boundary: ports 0 and 65535" do
          it "binds an ephemeral port and the largest port with the requested backlog limits" do
            outcome = HTTPSAppProbe.outcome(flags)
            port, _, backlog = (outcome.value_for("port_0") || fail(outcome.output)).partition(',')
            port.to_u16.should be > 0
            backlog.should eq "1"
            outcome.value_for("port_65535").should eq "65535,65535"
          end
        end

        context "just past the boundary: ports -1 and 65536" do
          it "reports the same ArgumentError as plain TCP before binding" do
            outcome = HTTPSAppProbe.outcome(flags)
            {-1, 65_536}.each do |port|
              outcome.value_for("port_#{port}").should_not be_nil
              outcome.value_for("port_#{port}").should eq "ArgumentError: server.port must be between 0 and 65535 to bind, got #{port}"
            end
          end
        end

        it "answers while another handshake is silent" do
          outcome = HTTPSAppProbe.outcome(flags)
          outcome.value_for("beside_silent").should eq("200"), outcome.output
        end

        context "at the boundary: TLS 1.3 with each TCP option on and off" do
          it "applies the requested options to the listener and accepted socket" do
            outcome = HTTPSAppProbe.outcome(flags)
            outcome.value_for("tls_version").should eq "TLSv1.3"
            outcome.value_for("listen_backlog").should eq "77"
            {true, false}.each do |enabled|
              outcome.value_for("reuse_#{enabled}").should eq enabled.to_s
              outcome.value_for("nodelay_#{enabled}").should eq enabled.to_s
            end
          end
        end

        context "just past the boundary: a TLS 1.1 or 1.2 client" do
          it "sends a fatal protocol_version alert and frees the connection slot" do
            outcome = HTTPSAppProbe.outcome(flags)
            {"1_1", "1_2"}.each do |version|
              outcome.value_for("tls_#{version}_client").should_not eq "server_hello"
              outcome.value_for("tls_#{version}_client").should eq("alert"), outcome.output
              outcome.value_for("tls_#{version}_alert_code").should eq "70"
            end
            outcome.value_for("after_failed_handshake").should eq "served after a failed handshake"
          end
        end
      end

      describe "#unbuffered_read" do
        it "reads a complete request on the next connection" do
          HTTPSAppProbe.outcome(flags).value_for("after_tls_slow_head").should eq "served after a slow head"
        end

        context "at the boundary: the head deadline expires mid-record" do
          it "closes the transport under the TLS socket" do
            outcome = HTTPSAppProbe.outcome(flags)
            outcome.value_for("tls_slow_head").should eq "closed"
            (outcome.value_for("tls_slow_head_seconds") || "99").to_f.should be < 2.5
          end
        end

        context "just past the boundary: the declared body is incomplete" do
          it "reports the client error to the handler" do
            result = HTTPSAppProbe.outcome(flags).value_for("tls_truncated_body")
            result.to_s.starts_with?("read ").should be_false
            result.should eq "raised HTTP::Server::ClientError"
          end
        end
      end

      # collar: none, a peek consumes no input. Check both one byte and end of stream.
      describe ".wait_for_plaintext" do
        it "leaves the last byte for the reader and returns zero at EOF" do
          outcome = HTTPSAppProbe.outcome(flags)
          {true, false}.each do |enabled|
            outcome.value_for("waiting_#{enabled}").should eq "1,120"
            outcome.value_for("eof_#{enabled}").should eq "0"
          end
        end
      end

      describe ".protocols_for" do
        it "selects HTTP/1.1 on a plain HTTP server" do
          HTTPSAppProbe.outcome(flags).value_for("alpn").should eq "http/1.1"
        end

        context "at the boundary: the dual server enables HTTP/2" do
          it "answers the Beryl client over h2" do
            HTTPSAppProbe.outcome(flags).value_for("dual_true").should eq "HTTP/2 200 served after a failed handshake"
          end
        end

        context "just past the boundary: the dual server disables HTTP/2" do
          it "declines h2 and answers the same client over HTTP/1.1" do
            reply = HTTPSAppProbe.outcome(flags).value_for("dual_false")
            reply.to_s.starts_with?("HTTP/2").should be_false
            reply.should eq "HTTP/1.1 200 served after a failed handshake"
          end
        end
      end

      describe ".start_client_session" do
        it "delivers the entire message over TLS 1.3 in either mode" do
          outcome = HTTPSAppProbe.outcome(flags)
          {"implicit_tls", "starttls"}.each do |key|
            outcome.value_for(key).should eq("delivered"), outcome.output
            outcome.value_for("#{key}_body_seen").should eq "true"
          end
        end

        context "at the boundary: the mail server offers the minimum version" do
          it "delivers the body after STARTTLS and over implicit TLS" do
            outcome = HTTPSAppProbe.outcome(flags)
            {"implicit", "starttls"}.each do |mode|
              if policy.mail_minimum == 0x0303
                outcome.value_for("#{mode}_771").should eq("delivered"), outcome.output
                outcome.value_for("#{mode}_771_peer").should eq "TLSv1.2 delivered"
              else
                key = mode == "implicit" ? "implicit_tls" : "starttls"
                outcome.value_for(key).should eq "delivered"
                outcome.value_for("#{key}_body_seen").should eq "true"
              end
            end
          end
        end

        context "just past the boundary: servers below the minimum" do
          it "names the required versions and sends no message" do
            outcome = HTTPSAppProbe.outcome(flags)
            (0x0302_u16...policy.mail_minimum).each do |version|
              {"implicit", "starttls"}.each do |mode|
                key = "#{mode}_#{version}"
                outcome.value_for(key).should_not eq "delivered"
                outcome.value_for(key).to_s.should match(/\ASMTP TLS with localhost failed: #{Regex.escape(policy.mail_requirement)}, and it did not \([^\s)].*\)\z/), outcome.output
                outcome.value_for("#{key}_peer").should eq "refused"
              end
            end
          end
        end
      end
    end
  end

  context "OpenSSL" do
    describe "fallback handshake and reader allocation" do
      it "allows zero growth and exactly the RSS limit, then names the first excess byte" do
        allocation_failure("rss_200", 0_u64, RSS_GROWTH_LIMIT).should be_nil
        allocation_failure("rss_200", RSS_GROWTH_LIMIT, RSS_GROWTH_LIMIT).should be_nil
        allocation_failure("rss_200", RSS_GROWTH_LIMIT + 1_u64, RSS_GROWTH_LIMIT).should eq "rss_200=16777217 is over its ceiling of 16777216 bytes"
      end

      # GC covers both Crystal endpoints, including the reader and its first
      # refill across a 16 KiB TLS record. RSS also sees native allocations.
      {"refused", "0", "1", "16383", "16384", "16385"}.each do |size|
        it "bounds Crystal allocations for input #{size} and fails one byte below the reading" do
          outcome = HTTPSAppProbe.outcome("-Duse_openssl")
          key = "allocated_#{size}"
          samples = (outcome.value_for(key) || fail(outcome.output)).split(',').map(&.to_u64)
          samples.size.should eq 5
          measured = samples.min
          measured.should be > 0_u64
          ceiling = size == "refused" ? 131_072_u64 : 393_216_u64
          allocation_failure(key, measured, ceiling).should be_nil
          allocation_failure(key, measured, measured).should be_nil
          allocation_failure(key, measured, measured - 1_u64).should eq "#{key}=#{measured} is over its ceiling of #{measured - 1_u64} bytes"
        end
      end

      it "bounds resident growth across 100 successful and 100 refused handshakes" do
        outcome = HTTPSAppProbe.outcome("-Duse_openssl")
        before, after = (outcome.value_for("rss_200") || fail(outcome.output)).split(',').map(&.to_u64)
        before.should be > 0_u64
        after.should be > 0_u64
        growth = after > before ? after - before : 0_u64
        allocation_failure("rss_200", growth, RSS_GROWTH_LIMIT).should be_nil
      end
    end

    describe ".server_context" do
      it "negotiates the configured cipher and group" do
        outcome = HTTPSAppProbe.outcome("-Duse_openssl")
        outcome.value_for("cipher_suite").should eq "TLS_CHACHA20_POLY1305_SHA256"
        outcome.value_for("group").should eq "Secp256r1"
      end

      context "at the boundary: zero through sixteen session tickets" do
        it "applies the minimum, default and maximum" do
          outcome = HTTPSAppProbe.outcome("-Duse_openssl")
          {0_u8, 1_u8, 16_u8}.each { |count| outcome.value_for("tickets_#{count}").should eq count.to_s }
        end
      end

      context "just past the boundary: ticket counts outside the configured range" do
        it "names the setting and bad count" do
          outcome = HTTPSAppProbe.outcome("-Duse_openssl")
          {-1, 17}.each do |count|
            outcome.value_for("tickets_#{count}").should_not eq count.to_s
            outcome.value_for("tickets_#{count}").should eq "Amber::Exceptions::ConfigurationError: server.ssl.session_ticket_count must be between 0 and 16, got #{count}"
          end
        end
      end

      it "applies the whole default group list or names the unsupported setting at startup" do
        outcome = HTTPSAppProbe.outcome("-Duse_openssl")
        expected = if outcome.value_for("hybrid_supported") == "true"
                     "Amber::TLS::OpenSSLBackend::ServerContext"
                   else
                     "Amber::Exceptions::ConfigurationError: OpenSSL cannot apply server.ssl.key_exchange_groups: X25519MLKEM768:x25519:P-256. Name groups this OpenSSL supports, such as x25519 and secp256r1, or drop -Duse_openssl."
                   end
        outcome.value_for("default_context").should eq expected
      end
    end

    # collar: none, the bits are fixed. Both contexts and all seven bits are read.
    describe ".mail_context" do
      # Crystal 1.22.0 sets them by default. The Crystal 1.22.0 job fails without the repair.
      {"listener", "mail"}.each do |name|
        it "leaves the option bits that OpenSSL 3 reused off for #{name}" do
          HTTPSAppProbe.outcome("-Duse_openssl").value_for("#{name}_reused_options").should eq "0"
        end
      end
    end

    # collar: none, one close per TCP_NODELAY setting on a real connection that the client closed first.
    describe "#close" do
      {true, false}.each do |enabled|
        it "succeeds after the client closed first, with TCP_NODELAY #{enabled}" do
          outcome = HTTPSAppProbe.outcome("-Duse_openssl")
          outcome.value_for("closed_after_client_#{enabled}").should eq("true,true"), outcome.output
        end
      end
    end

    # collar: none, the reader behind every HTTP loop. A corrupt record on a real connection drives it.
    describe "#unbuffered_read" do
      {"write", "close"}.each do |operation|
        it "reports a corrupt record as an error, never as the end of the connection, before a #{operation}" do
          HTTPSAppProbe.outcome("-Duse_openssl").value_for("#{operation}_read_error").should eq "IO::Error,OpenSSL::SSL::Error"
        end
      end
    end

    describe "#alpn_protocols=" do
      it "prefers the explicit server order over the client order" do
        HTTPSAppProbe.outcome("-Duse_openssl").value_for("explicit_true").should eq "http/1.1"
      end

      context "at the boundary: one or 255 bytes" do
        it "accepts the protocol name" do
          outcome = HTTPSAppProbe.outcome("-Duse_openssl")
          {1, 255}.each { |size| outcome.value_for("alpn_#{size}").should eq "accepted" }
        end
      end

      context "just past the boundary: zero or 256 bytes" do
        it "names the invalid setting" do
          outcome = HTTPSAppProbe.outcome("-Duse_openssl")
          {0, 256}.each do |size|
            outcome.value_for("alpn_#{size}").should_not eq "accepted"
            outcome.value_for("alpn_#{size}").should eq "Amber::Exceptions::ConfigurationError: list_of_alpn_protocols entries must contain 1 to 255 bytes"
          end
        end
      end
    end

    context "when the certificate does not verify" do
      it "refuses an unknown CA and a wrong host before the envelope, then delivers" do
        outcome = HTTPSAppProbe.outcome("-Duse_openssl")
        {"starttls_untrusted_root" => "localhost", "starttls_mismatched_host" => "0.0.0.0"}.each do |key, host|
          reason = outcome.value_for(key).to_s
          reason.should start_with("SMTP TLS with #{host} failed: SSL_connect:")
          reason.should contain "certificate verify failed"
          outcome.lines_for(key).should eq(lines_up_to_starttls("220 ready\r\n") << "TLS handshake failed")
          outcome.lines_for("#{key}_then_valid").should eq LIST_OF_LINES_OF_A_STARTTLS_DELIVERY
        end
      end
    end

    # collar: none, the HTTP writer supplies the record bytes. Exercise it through a full response.
    describe "#unbuffered_write" do
      it "translates a failed record write and releases the transport on cleanup" do
        outcome = HTTPSAppProbe.outcome("-Duse_openssl")
        outcome.value_for("write_error").should eq("IO::Error,OpenSSL::SSL::Error,true"), outcome.output
        outcome.value_for("write_reason").to_s.should match(/\ASSL_write: \S/)
        outcome.value_for("write_closed").should eq "true,true"
      end

      it "sends a complete response over the negotiated connection" do
        HTTPSAppProbe.outcome("-Duse_openssl").value_for("body").should eq "served over TLS"
      end
    end

    # collar: none, the HTTP server calls it. A silent and a failed handshake drive it.
    describe "#accept" do
      it "leaves the listener free while one client is silent and after one fails" do
        outcome = HTTPSAppProbe.outcome("-Duse_openssl")
        outcome.value_for("beside_silent").should eq "200"
        outcome.value_for("after_failed_handshake").should eq "served after a failed handshake"
      end
    end

    # collar: none, the accepted connection owns the transport.
    describe "#unbuffered_close" do
      it "translates a failed close notification and releases the transport" do
        outcome = HTTPSAppProbe.outcome("-Duse_openssl")
        outcome.value_for("close_error").should eq("IO::Error,OpenSSL::SSL::Error,true"), outcome.output
        outcome.value_for("close_reason").to_s.should match(/\ASSL_shutdown: \S/)
        outcome.value_for("close_closed").should eq "true,true"
      end
    end

    describe "WebSocket heartbeat cleanup" do
      it "disconnects once when the heartbeat and the close frame fail" do
        outcome = HTTPSAppProbe.outcome("-Duse_openssl")
        outcome.value_for("registered_before").should eq "true"
        outcome.value_for("escaped").should eq "none"
        outcome.value_for("registered_after").should eq "false"
        outcome.value_for("wire_closed").should eq "true"
        outcome.value_for("disconnects").should eq "1"
        {"fragmented_ping", "invalid_text"}.each do |label|
          outcome.value_for("#{label}_final").should eq "false,false,1,1"
        end
      end
    end
  end
end

describe Amber::WebSockets::Channel do
  describe ".broadcast_to" do
    it "returns to the caller after a failed broadcast" do
      HTTPSAppProbe.outcome("-Duse_openssl").value_for("after_broadcast").should eq "true"
    end

    context "at the boundary: the registered subscriber is still present" do
      it "keeps the subscriber in the room until disconnect" do
        HTTPSAppProbe.outcome("-Duse_openssl").value_for("present_before").should eq "true"
      end
    end

    context "just past the boundary: the subscriber's TLS wire is closed" do
      it "contains the OpenSSL error and leaves cleanup to the heartbeat" do
        outcome = HTTPSAppProbe.outcome("-Duse_openssl")
        outcome.value_for("wire_failure").should eq "OpenSSL::SSL::Error"
        outcome.value_for("present_after").should eq "false"
        outcome.value_for("escaped").should_not eq "OpenSSL::SSL::Error"
      end
    end
  end
end
