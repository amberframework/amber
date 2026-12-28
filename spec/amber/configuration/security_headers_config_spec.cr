require "../../spec_helper"

module Amber::Configuration
  describe SecurityHeadersConfig do
    describe "#frame_options=" do
      it "emits a selected framing policy" do
        config = SecurityHeadersConfig.new
        config.frame_options = "SAMEORIGIN"
        config.list_of_headers.should contain({"X-Frame-Options", "SAMEORIGIN"})
      end

      context "at the boundary: RFC 7034 section 2.1 framing policies" do
        it "defaults to DENY, emits SAMEORIGIN and omits an empty setting" do
          config = SecurityHeadersConfig.new
          config.list_of_headers.should contain({"X-Frame-Options", "DENY"})
          config.frame_options = "SAMEORIGIN"
          config.list_of_headers.should contain({"X-Frame-Options", "SAMEORIGIN"})
          config.frame_options = ""
          config.list_of_headers.map(&.first).should_not contain("X-Frame-Options")
          SecurityHeadersConfig.from_yaml(%(frame_options: "deny")).frame_options.should eq "deny"
        end
      end

      context "just past the boundary: unknown or incomplete policies" do
        it "refuses ALLOWALL and keeps the last accepted setting" do
          config = SecurityHeadersConfig.new
          config.frame_options = "SAMEORIGIN"
          ["DÉNY", "DEN\xFF", "ALLOWALL", "DEN", "SAMEORIGINX", " ", "DENY, SAMEORIGIN", "ALLOW-FROM"].each do |value|
            failure = expect_raises(Amber::Exceptions::ConfigurationError) do
              config.frame_options = value
            end
            failure.message.should eq "security_headers.frame_options must be DENY, SAMEORIGIN or empty"
            config.frame_options.should eq "SAMEORIGIN"
          end
          config.frame_options = "DENY"
          config.frame_options.should eq "DENY"
        end
      end

      it "traces X-Frame-Options across omission, acceptance, refusal and replacement within the allocation budget" do
        config = Amber::Configuration::SecurityHeadersConfig.new
        list_of_observed_headers = [] of Tuple(String, String)?
        config.frame_options = ""
        list_of_observed_headers << config.list_of_headers.find { |entry| entry.first == "X-Frame-Options" }
        config.frame_options = "DENY"
        list_of_observed_headers << config.list_of_headers.find { |entry| entry.first == "X-Frame-Options" }
        error = expect_raises(Amber::Exceptions::ConfigurationError) do
          config.frame_options = "ALLOWALL"
        end
        error.message.should eq "security_headers.frame_options must be DENY, SAMEORIGIN or empty"
        list_of_observed_headers << config.list_of_headers.find { |entry| entry.first == "X-Frame-Options" }
        config.frame_options = "SAMEORIGIN"
        list_of_observed_headers << config.list_of_headers.find { |entry| entry.first == "X-Frame-Options" }
        list_of_observed_headers.should eq [nil, {"X-Frame-Options", "DENY"}, {"X-Frame-Options", "DENY"}, {"X-Frame-Options", "SAMEORIGIN"}]

        expect_allocation_under(1_024_u64, "replace X-Frame-Options twice") do
          config.frame_options = "DENY"
          config.frame_options = "SAMEORIGIN"
        end
      end
    end

    describe "defaults" do
      it "has secure default values" do
        config = SecurityHeadersConfig.new
        config.content_type_options.should eq "nosniff"
        config.frame_options.should eq "DENY"
        config.content_security_policy.should eq "frame-ancestors 'none'"
        config.referrer_policy.should eq "strict-origin-when-cross-origin"
      end

      it "pins only this host with HSTS, leaving sibling subdomains alone" do
        SecurityHeadersConfig.new.strict_transport_security.should eq "max-age=63072000"
      end

      it "leaves the feature-disabling and popup-severing headers off" do
        config = SecurityHeadersConfig.new
        config.permissions_policy.should eq ""
        config.cross_origin_opener_policy.should eq ""
        config.list_of_headers.map(&.first).should_not contain "Permissions-Policy"
        config.list_of_headers.map(&.first).should_not contain "Cross-Origin-Opener-Policy"
      end

      it "is present on a new AppConfig" do
        AppConfig.new.security_headers.frame_options.should eq "DENY"
      end
    end

    describe "YAML deserialization" do
      it "raises for a misspelled key instead of keeping that header's default" do
        expect_raises(YAML::ParseException, /content_security_polcy/) do
          SecurityHeadersConfig.from_yaml(%(content_security_polcy: "default-src 'self'"))
        end
      end

      it "overrides only the keys the YAML names" do
        yaml = <<-YAML
          frame_options: "SAMEORIGIN"
          referrer_policy: "no-referrer"
          YAML

        config = SecurityHeadersConfig.from_yaml(yaml)
        config.frame_options.should eq "SAMEORIGIN"
        config.referrer_policy.should eq "no-referrer"
        config.content_type_options.should eq "nosniff"
      end
    end

    describe "#each_header" do
      it "yields the same names and values, in the same order, as #list_of_headers" do
        config = SecurityHeadersConfig.new
        config.permissions_policy = "camera=()"
        config.frame_options = ""

        list_of_yielded = [] of Tuple(String, String)
        config.each_header { |header_name, value| list_of_yielded << {header_name, value} }

        list_of_yielded.should eq config.list_of_headers
        list_of_yielded.map(&.first).should eq [
          "X-Content-Type-Options",
          "Content-Security-Policy",
          "Referrer-Policy",
          "Permissions-Policy",
        ]
      end

      # Held at zero: the pipe calls it on every request. The list it
      # replaced there cost about 350 bytes a request.
      it "allocates nothing" do
        config = SecurityHeadersConfig.new
        value_bytes = 0_i64
        500.times { config.each_header { |_header_name, value| value_bytes += value.bytesize } }

        # The least of `AllocationHelper::MEASUREMENT_SAMPLES` samples of
        # 10,000 calls each, so another fiber's allocation is left out.
        bytes_per_call = bytes_allocated_per_call(10_000) do
          config.each_header { |_header_name, value| value_bytes += value.bytesize }
        end

        value_bytes.should be > 0
        bytes_per_call.should eq 0
      end
    end

    describe "#list_of_headers" do
      it "pairs each always-sent header with its value" do
        list_of_headers = SecurityHeadersConfig.new.list_of_headers
        list_of_headers.map(&.first).should eq [
          "X-Content-Type-Options",
          "X-Frame-Options",
          "Content-Security-Policy",
          "Referrer-Policy",
        ]
      end

      it "leaves out a header whose value is empty" do
        config = SecurityHeadersConfig.new
        config.frame_options = ""
        config.list_of_headers.map(&.first).should_not contain "X-Frame-Options"
      end

      it "never includes Strict-Transport-Security" do
        SecurityHeadersConfig.new.list_of_headers.map(&.first).should_not contain "Strict-Transport-Security"
      end
    end

    describe "#strict_transport_security=" do
      it "enables the zero-age policy that clears HSTS" do
        config = SecurityHeadersConfig.new
        config.strict_transport_security = "max-age=0"
        config.sends_strict_transport_security?.should be_true
      end

      context "at the boundary: RFC 6797 sections 6.1 and 6.1.1" do
        it "accepts zero, an unbounded decimal and the optional directives" do
          config = SecurityHeadersConfig.new
          ["max-age=0", "max-age=63072000; includeSubDomains; preload",
           "MAX-AGE = \"0\"", "max-age=#{"9" * 80}", "example=\"a;b\"; max-age=1", "max-age=\"\\1\"; example=\"a\\\";b\""].each do |value|
            config.strict_transport_security = value
            config.strict_transport_security.should eq value
            config.sends_strict_transport_security?.should be_true
          end
          config.strict_transport_security = ""
          config.sends_strict_transport_security?.should be_false
        end
      end

      context "just past the boundary: missing, negative or malformed max-age" do
        it "refuses malformed UTF-8 in a quoted extension before replacing the policy" do
          config = SecurityHeadersConfig.new
          config.strict_transport_security = "max-age=60"
          policy = "max-age=1; example=\"a\xFFb\""
          policy.valid_encoding?.should be_false
          failure = expect_raises(Amber::Exceptions::ConfigurationError) do
            config.strict_transport_security = policy
          end
          failure.message.should eq "security_headers.strict_transport_security must be empty or contain valid HSTS directives with one nonnegative max-age"
          config.strict_transport_security.should eq "max-age=60"
          config.strict_transport_security = "max-age=1"
          config.strict_transport_security.should eq "max-age=1"
        end

        it "keeps the last valid setting after each refusal" do
          config = SecurityHeadersConfig.new
          config.strict_transport_security = "max-age=0"
          ["includeSubDomains", "max-age=-1", "max-age=", "max-age=+1", "max-age=1.0",
           "max-age=1,2", "max-age", "max-age=1; MAX-AGE=2", "max-age=1; includeSubDomains=yes",
           "max-age=1; preload; PRELOAD", "max-age=1; invalid name", "max-age=\"1", "max-age=\"\"", "max-age=1; ext=\"a\"\"b\""].each do |value|
            failure = expect_raises(Amber::Exceptions::ConfigurationError) do
              config.strict_transport_security = value
            end
            failure.message.should eq "security_headers.strict_transport_security must be empty or contain valid HSTS directives with one nonnegative max-age"
            config.strict_transport_security.should eq "max-age=0"
          end
          config.strict_transport_security = "max-age=1"
          config.strict_transport_security.should eq "max-age=1"
        end
      end

      context "at the boundary: extension values in RFC 6797 section 6.1" do
        it "accepts a single token character, empty quotes and escaped printable ASCII" do
          config = SecurityHeadersConfig.new
          ["max-age=1; ext=x", "max-age=1; ext=\"\"", "max-age=1; ext=\"\\~\""].each do |policy|
            config.strict_transport_security = policy
            config.strict_transport_security.should eq policy
          end
        end

        it "accepts valid UTF-8 text inside a quoted extension value" do
          config = SecurityHeadersConfig.new
          ["max-age=1; ext=\"\u00E9\"", "max-age=1; ext=\"a\u{1F600}b\""].each do |policy|
            policy.valid_encoding?.should be_true
            config.strict_transport_security = policy
            config.strict_transport_security.should eq policy
            config.sends_strict_transport_security?.should be_true
          end
        end
      end

      context "just past the boundary: invalid extension values" do
        it "rejects an empty token and an escaped non-ASCII character before assignment" do
          config = SecurityHeadersConfig.new
          config.strict_transport_security = "max-age=1; ext=x"
          ["max-age=1; ext=", "max-age=1; ext=\"\\\u0080\""].each do |policy|
            failure = expect_raises(Amber::Exceptions::ConfigurationError) do
              config.strict_transport_security = policy
            end
            failure.message.should eq "security_headers.strict_transport_security must be empty or contain valid HSTS directives with one nonnegative max-age"
            config.strict_transport_security.should eq "max-age=1; ext=x"
          end
        end

        it "rejects escaped DEL at the HTTP header boundary before assignment" do
          config = SecurityHeadersConfig.new
          config.strict_transport_security = "max-age=1; ext=\"\\~\""
          failure = expect_raises(Amber::Exceptions::ConfigurationError) do
            config.strict_transport_security = "max-age=1; ext=\"\\\u007f\""
          end
          failure.message.should eq "security_headers.strict_transport_security must not contain a line break or another control character"
          config.strict_transport_security.should eq "max-age=1; ext=\"\\~\""
        end
      end

      context "at the boundary: a one-character extension name and escaped HTAB" do
        it "accepts both minimum values and preserves the exact policy" do
          config = SecurityHeadersConfig.new
          policy = "max-age=0; x=\"\\\t\""
          config.strict_transport_security = policy
          config.strict_transport_security.should eq policy
        end
      end

      context "just past the boundary: a missing directive name or control byte" do
        it "refuses a line feed after accepting an escaped tab and keeps the policy" do
          config = SecurityHeadersConfig.new
          accepted = "max-age=0; x=\"\\\t\""
          config.strict_transport_security = accepted
          config.strict_transport_security.should eq accepted
          error = expect_raises(Amber::Exceptions::ConfigurationError) do
            config.strict_transport_security = "max-age=0; x=\"\\\n\""
          end
          error.message.should eq "security_headers.strict_transport_security must not contain a line break or another control character"
          config.strict_transport_security.should eq accepted
        end

        it "rejects the empty name independently of its value" do
          config = SecurityHeadersConfig.new
          config.strict_transport_security = "max-age=0; x=y"
          error = expect_raises(Amber::Exceptions::ConfigurationError) do
            config.strict_transport_security = "max-age=0; =y"
          end
          error.message.should eq "security_headers.strict_transport_security must be empty or contain valid HSTS directives with one nonnegative max-age"
          config.strict_transport_security.should eq "max-age=0; x=y"
        end

        it "refuses the byte below escaped HTAB without replacing the policy" do
          config = SecurityHeadersConfig.new
          accepted = "max-age=0; x=\"\\\t\""
          config.strict_transport_security = accepted
          error = expect_raises(Amber::Exceptions::ConfigurationError) do
            config.strict_transport_security = "max-age=0; x=\"\\\u0008\""
          end
          error.message.should eq "security_headers.strict_transport_security must not contain a line break or another control character"
          config.strict_transport_security.should eq accepted
        end
      end

      it "traces Strict-Transport-Security across omission, acceptance, refusal and replacement within the allocation budget" do
        config = Amber::Configuration::SecurityHeadersConfig.new
        list_of_observations = [] of Tuple(Bool, String)
        config.strict_transport_security = ""
        list_of_observations << {config.sends_strict_transport_security?, config.strict_transport_security}
        missing_age = expect_raises(Amber::Exceptions::ConfigurationError) do
          config.strict_transport_security = "includeSubDomains"
        end
        missing_age.message.should eq "security_headers.strict_transport_security must be empty or contain valid HSTS directives with one nonnegative max-age"
        list_of_observations << {config.sends_strict_transport_security?, config.strict_transport_security}
        config.strict_transport_security = "max-age=0"
        list_of_observations << {config.sends_strict_transport_security?, config.strict_transport_security}
        error = expect_raises(Amber::Exceptions::ConfigurationError) do
          config.strict_transport_security = "max-age=-1"
        end
        error.message.should eq "security_headers.strict_transport_security must be empty or contain valid HSTS directives with one nonnegative max-age"
        list_of_observations << {config.sends_strict_transport_security?, config.strict_transport_security}
        config.strict_transport_security = "max-age=1; includeSubDomains"
        list_of_observations << {config.sends_strict_transport_security?, config.strict_transport_security}
        list_of_observations.should eq [{false, ""}, {false, ""}, {true, "max-age=0"}, {true, "max-age=0"}, {true, "max-age=1; includeSubDomains"}]

        expect_allocation_under(4_096_u64, "replace Strict-Transport-Security twice") do
          config.strict_transport_security = "max-age=0"
          config.strict_transport_security = "max-age=1; includeSubDomains"
        end
      end
    end

    describe "#sends_strict_transport_security?" do
      it "is true by default and false when the value is empty" do
        config = SecurityHeadersConfig.new
        config.sends_strict_transport_security?.should be_true
        config.strict_transport_security = ""
        config.sends_strict_transport_security?.should be_false
      end
    end

    describe "#validate!" do
      context "at the boundary: frame_options" do
        it "accepts SAMEORIGIN from YAML" do
          config = SecurityHeadersConfig.from_yaml(%(frame_options: "SAMEORIGIN"))
          config.validate!
          config.frame_options.should eq "SAMEORIGIN"
        end
      end

      context "just past the boundary: invalid frame_options" do
        it "rejects a non-ASCII framing policy in YAML" do
          failure = expect_raises(Amber::Exceptions::ConfigurationError) do
            SecurityHeadersConfig.from_yaml(%(frame_options: "DÉNY"))
          end
          failure.message.should eq "Configuration errors:\n  - security_headers.frame_options must be DENY, SAMEORIGIN or empty"
        end

        it "reports the exact setting when YAML supplies an unknown policy" do
          failure = expect_raises(Amber::Exceptions::ConfigurationError) do
            SecurityHeadersConfig.from_yaml(%(frame_options: "ALLOWALL"))
          end
          failure.message.should eq "Configuration errors:\n  - security_headers.frame_options must be DENY, SAMEORIGIN or empty"
        end
      end

      context "at the boundary: strict_transport_security" do
        it "allows zero in YAML" do
          config = SecurityHeadersConfig.from_yaml(%(strict_transport_security: "max-age=0"))
          config.validate!
          config.strict_transport_security.should eq "max-age=0"
        end
      end

      context "just past the boundary: invalid strict_transport_security" do
        it "names the setting when YAML omits max-age or sets it below zero" do
          ["includeSubDomains", "max-age=-1"].each do |value|
            failure = expect_raises(Amber::Exceptions::ConfigurationError) do
              SecurityHeadersConfig.from_yaml(%(strict_transport_security: "#{value}"))
            end
            failure.message.should eq "Configuration errors:\n  - security_headers.strict_transport_security must be empty or contain valid HSTS directives with one nonnegative max-age"
          end
        end
      end

      it "passes for the defaults" do
        SecurityHeadersConfig.new.validate!
      end

      it "is part of AppConfig#validate!" do
        config = AppConfig.new
        config.server.secret_key_base = "a" * 64
        config.validate!
      end
    end

    describe "assigning a value" do
      it "raises for a value containing a line break and keeps the old value" do
        config = SecurityHeadersConfig.new
        expect_raises(Amber::Exceptions::ConfigurationError, /security_headers\.referrer_policy/) do
          config.referrer_policy = "no-referrer\r\nSet-Cookie: injected=1"
        end
        config.referrer_policy.should eq "strict-origin-when-cross-origin"
      end

      it "raises for NUL, DEL and other control characters that HTTP headers refuse" do
        ["DENY\u0000", "DENY\u007F", "DENY\u0001"].each do |value|
          config = SecurityHeadersConfig.new
          expect_raises(Amber::Exceptions::ConfigurationError, /security_headers\.frame_options/) do
            config.frame_options = value
          end
        end
      end

      it "accepts a tab, as HTTP headers do" do
        config = SecurityHeadersConfig.new
        config.permissions_policy = "camera=(),\tmicrophone=()"
        config.permissions_policy.should eq "camera=(),\tmicrophone=()"
      end
    end

    describe "the bytes at each edge of the header value grammar (RFC 9110 section 5.5)" do
      it "accepts tab, space, tilde and obs-text on assignment" do
        {0x09_u8, 0x20_u8, 0x7e_u8, 0x80_u8, 0xff_u8}.each do |byte|
          value = String.new(Bytes[0x61, byte, 0x62])
          config = SecurityHeadersConfig.new
          config.permissions_policy = value
          config.permissions_policy.should eq value
        end
      end

      it "refuses 0x08, 0x1F and DEL on assignment and keeps the old value" do
        {0x08_u8, 0x1f_u8, 0x7f_u8}.each do |byte|
          config = SecurityHeadersConfig.new
          previous = config.permissions_policy
          error = expect_raises(Amber::Exceptions::ConfigurationError) do
            config.permissions_policy = String.new(Bytes[0x61, byte, 0x62])
          end
          error.message.should eq "security_headers.permissions_policy must not contain a line break or another control character"
          config.permissions_policy.should eq previous
        end
      end

      it "accepts tab, space, tilde, U+0080 and U+00FF while loading" do
        { {"\\t", "\t"}, {" ", " "}, {"~", "~"}, {"\\x80", "\u0080"}, {"\\u00FF", "\u00FF"} }.each do |written, loaded|
          config = SecurityHeadersConfig.from_yaml(%(permissions_policy: "a#{written}b"))
          config.permissions_policy.should eq "a#{loaded}b"
        end
      end

      it "refuses 0x08, 0x1F and DEL while loading" do
        {"\\x08", "\\x1F", "\\x7F"}.each do |written|
          error = expect_raises(Amber::Exceptions::ConfigurationError) do
            SecurityHeadersConfig.from_yaml(%(permissions_policy: "a#{written}b"))
          end
          error.message.should eq "Configuration errors:\n  - security_headers.permissions_policy must not contain a line break or another control character"
        end
      end
    end

    describe "YAML loading" do
      it "raises for a control character while loading" do
        expect_raises(Amber::Exceptions::ConfigurationError, /security_headers\.frame_options/) do
          SecurityHeadersConfig.from_yaml(%(frame_options: "DENY\\x01"))
        end
      end
    end
  end
end
