module Amber
  # Builds the TLS context of the HTTPS listener from the configured key and
  # certificate files.
  #
  # TLS is opt-in: an app that serves HTTPS itself (`server.ssl.key_file` and
  # `server.ssl.cert_file`) or sends mail over SMTP TLS adds
  # `require "amber/tls"`, which serves TLS 1.3. Without that require,
  # `generate_tls` raises `Amber::Exceptions::TLSNotCompiledIn`, which names
  # that require.
  class SSL
    def initialize(@key_file : String, @cert_file : String)
    end

    # Returns the server context for the key and certificate files when the
    # app requires "amber/tls". The build selects the implementation.
    def generate_tls
      # Expanded when this method is instantiated, after every file is
      # required, so `require "amber/tls"` may come before or after
      # `require "amber"`.
      {% if Amber::TLS.has_constant?(:Backend) %}
        Amber::TLS::Backend.server_context(@key_file, @cert_file)
      {% else %}
        raise Amber::Exceptions::TLSNotCompiledIn.new(Amber::TLS::LISTENER)
      {% end %}
    end
  end

  # Whether this app was built with TLS. `require "amber/tls"` adds
  # `Amber::TLS::Backend`, which the HTTPS listener and the SMTP mailer's TLS
  # use.
  module TLS
    # The feature names `Amber::Exceptions::TLSNotCompiledIn` reports.
    LISTENER     = "The HTTPS listener (server.ssl.key_file and server.ssl.cert_file)"
    STARTTLS     = "SMTP STARTTLS or implicit TLS (mailer smtp use_tls or use_implicit_tls)"
    HTTP2_CLIENT = "The HTTP/2 client over TLS (Amber::HTTP2::Client with tls)"

    # The TLS 1.3 requirement, as `Amber::Mailer::SMTPAdapter` reports it
    # when a mail server cannot meet it.
    TLS_1_3_REQUIREMENT = "Amber speaks TLS 1.3 only (RFC 8446); the mail server must offer TLS 1.3"

    # Both listeners require TLS 1.3. Only the fallback also accepts TLS 1.2 for mail.
    # The bounds use the protocol numbers from RFC 8446, section 4.2.1.
    record VersionPolicy, listener_minimum : UInt16, mail_minimum : UInt16, maximum : UInt16, mail_requirement : String

    BERYL_POLICY    = VersionPolicy.new(0x0304_u16, 0x0304_u16, 0x0304_u16, TLS_1_3_REQUIREMENT)
    FALLBACK_POLICY = VersionPolicy.new(0x0304_u16, 0x0303_u16, 0x0304_u16, "the mail server must offer TLS 1.2 or TLS 1.3")

    # Resolves after the app's requires, including an optional amber/tls.
    macro finished
      {% if @type.has_constant?(:Backend) %}
        alias WireError = IO::Error | Backend::ProtocolError
      {% else %}
        alias WireError = IO::Error
      {% end %}
    end

    # A TLS session with a mail server could not start. `is_version_refused?`
    # tells that the server offered no supported version, and the message then states
    # the requirement.
    class ClientSessionFailed < Exception
      getter? is_version_refused : Bool

      # Adds the backend's version requirement only when the peer refused
      # the version. Other failures report the host and the original reason.
      def initialize(hostname : String, reason : String, @is_version_refused : Bool, requirement : String = TLS_1_3_REQUIREMENT)
        if @is_version_refused
          super("TLS with #{hostname} failed: #{requirement}, and it did not (#{reason})")
        else
          super("TLS with #{hostname} failed: #{reason}")
        end
      end
    end

    # Returns `true` when the app requires `amber/tls`.
    def self.compiled_in? : Bool
      {% if Amber::TLS.has_constant?(:Backend) %}
        true
      {% else %}
        false
      {% end %}
    end
  end
end
