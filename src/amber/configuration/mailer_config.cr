require "yaml"
require "./interval_limit"

module Amber::Configuration
  class SMTPConfig
    include YAML::Serializable

    property host : String = "localhost"
    property port : Int32 = 587
    property username : String? = nil
    property password : String? = nil
    # STARTTLS after the greeting (port 587). TLS 1.3 only.
    property use_tls : Bool = true
    # TLS from the first byte (port 465, RFC 8314). TLS 1.3 only; when set,
    # `use_tls` is not used.
    property use_implicit_tls : Bool = false
    # A PEM file of the certificates the mail server's chain is verified
    # against, in place of the Mozilla roots, e.g. a private CA.
    property ca_certificates_file : String? = nil
    property helo_domain : String = "localhost"

    # Timeout in seconds for opening the connection.
    @[YAML::Field(converter: Amber::Configuration::HTTP2Config::SecondsConverter)]
    property connect_timeout : Float64 = 30.0
    # Timeout in seconds for reading ordinary replies.
    @[YAML::Field(converter: Amber::Configuration::HTTP2Config::SecondsConverter)]
    property read_timeout : Float64 = 300.0
    # Timeout in seconds for writing to the server.
    @[YAML::Field(converter: Amber::Configuration::HTTP2Config::SecondsConverter)]
    property write_timeout : Float64 = 300.0
    # Timeout in seconds for reading the reply to the final DATA dot.
    @[YAML::Field(converter: Amber::Configuration::HTTP2Config::SecondsConverter)]
    property data_termination_timeout : Float64 = 600.0

    def_equals @host, @port, @username, @password, @use_tls, @use_implicit_tls, @ca_certificates_file, @helo_domain,
      @connect_timeout, @read_timeout, @write_timeout, @data_termination_timeout

    def initialize
    end
  end

  class MailerConfig
    include YAML::Serializable

    property adapter : String = "memory"
    property default_from : String = "noreply@example.com"

    @[YAML::Field(key: "smtp")]
    property smtp : SMTPConfig = SMTPConfig.new

    def_equals @adapter, @default_from, @smtp

    def initialize
    end

    def adapter_symbol : Symbol
      case @adapter
      when "memory" then :memory
      when "smtp"   then :smtp
      else               :memory
      end
    end

    # Raises `Amber::Exceptions::ConfigurationError` listing every `mailer`
    # setting it refuses, so one boot reports them all; a single refusal
    # keeps its own message.
    def validate! : Nil
      list_of_refusals = [] of Amber::Exceptions::ConfigurationError

      if @adapter == "smtp"
        if @smtp.host.empty?
          list_of_refusals << Amber::Exceptions::ConfigurationError.new(
            "mailer.smtp.host must be set when mailer adapter is 'smtp'"
          )
        end
        unless @smtp.port.in?(1..65535)
          list_of_refusals << Amber::Exceptions::ConfigurationError.new(
            "mailer.smtp.port must be between 1 and 65535, got #{@smtp.port}"
          )
        end
      end

      {
        "mailer.smtp.connect_timeout"          => @smtp.connect_timeout,
        "mailer.smtp.read_timeout"             => @smtp.read_timeout,
        "mailer.smtp.write_timeout"            => @smtp.write_timeout,
        "mailer.smtp.data_termination_timeout" => @smtp.data_termination_timeout,
      }.each do |key, seconds|
        # Preserve the smallest supported wait when converting to a socket timeout.
        message = if seconds < 0.001
                    "#{key} must be at least 0.001 seconds, got #{seconds}"
                  else
                    IntervalLimit.error_for(key, seconds)
                  end
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(message) if message
      end

      Amber::Exceptions::ConfigurationError.raise_collected(list_of_refusals)
    end
  end
end
