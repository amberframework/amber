require "yaml"

module Amber::Configuration
  class AppConfig
    include YAML::Serializable

    property name : String = "Amber_App"

    @[YAML::Field(key: "server")]
    property server : ServerConfig = ServerConfig.new

    @[YAML::Field(key: "database")]
    property database : DatabaseConfig = DatabaseConfig.new

    @[YAML::Field(key: "session")]
    property session : SessionConfig = SessionConfig.new

    @[YAML::Field(key: "pubsub")]
    property pubsub : PubSubConfig = PubSubConfig.new

    @[YAML::Field(key: "logging")]
    property logging : LoggingConfig = LoggingConfig.new

    @[YAML::Field(key: "jobs", presence: true)]
    property jobs : JobsConfig = JobsConfig.new

    @[YAML::Field(ignore: true)]
    @jobs_present : Bool = false

    @[YAML::Field(key: "mailer", presence: true)]
    property mailer : MailerConfig = MailerConfig.new

    @[YAML::Field(ignore: true)]
    @mailer_present : Bool = false

    @[YAML::Field(key: "static")]
    property static : StaticConfig = StaticConfig.new

    @[YAML::Field(key: "params")]
    property params : ParamsConfig = ParamsConfig.new

    @[YAML::Field(key: "security_headers")]
    property security_headers : SecurityHeadersConfig = SecurityHeadersConfig.new

    # Configures the additional origins trusted by the CSRF pipe.
    @[YAML::Field(key: "csrf")]
    property csrf : CSRFConfig = CSRFConfig.new

    @[YAML::Field(key: "websockets")]
    property websockets : WebSocketsConfig = WebSocketsConfig.new

    @[YAML::Field(key: "secrets")]
    property secrets : Hash(String, String) = {} of String => String

    # Custom configuration sections loaded at runtime, as the raw YAML of each
    # section keyed by section name. Storing YAML rather than
    # `YAML::Serializable` instances keeps Amber from deserializing through the
    # union of every `YAML::Serializable` type in the program; that union
    # includes application models (Grant models among them), and their YAML
    # constructors may not compile.
    @[YAML::Field(ignore: true)]
    property custom_configs : Hash(String, String) = {} of String => String

    # Returns the top-level keys a V2 settings file may use for the sections
    # this class reads.
    def self.list_of_section_names : Array(String)
      list_of_section_names = [] of String
      {% for ivar in @type.instance_vars %}
        {% field = ivar.annotation(YAML::Field) %}
        {% unless field && field[:ignore] %}
          list_of_section_names << {{ (field && field[:key]) || ivar.name.stringify }}
        {% end %}
      {% end %}
      list_of_section_names
    end

    def initialize
    end

    # Returns true when this config says how to run jobs: its YAML had a
    # `jobs:` section, or code changed `jobs` from the defaults.
    def has_jobs_settings? : Bool
      @jobs_present || jobs != JobsConfig.new
    end

    # Returns true when this config says how to send mail: its YAML had a
    # `mailer:` section, or code changed `mailer` from the defaults.
    def has_mailer_settings? : Bool
      @mailer_present || mailer != MailerConfig.new
    end

    # Retrieve a registered custom configuration section by key and type.
    #
    # ## Example
    #
    # ```
    # stripe = Amber.settings.custom(:stripe, MyApp::StripeConfig)
    # stripe.api_key # => "sk_test_..."
    # ```
    #
    # The section is deserialized as *type* on each call, so keep the result
    # rather than calling this per request. When the YAML has no such section,
    # the default instance given to `Amber::Configuration.register` is returned.
    def custom(key : Symbol, type : T.class) : T forall T
      key_name = key.to_s
      if section_yaml = custom_configs[key_name]?
        return T.from_yaml(section_yaml)
      end

      registered_default = Amber::Configuration.custom_config_defaults[key_name]?
      return registered_default if registered_default.is_a?(T)

      raise Amber::Exceptions::ConfigurationError.new("Custom config #{key_name} is not registered as #{T}")
    end

    # Run validation on all subsystem configurations.
    # Collects all errors and raises a single ConfigurationError if any are found.
    def validate!(environment : Amber::Environment::Env? = nil) : Nil
      list_of_errors = [] of String

      begin
        server.validate!(environment)
      rescue ex : Amber::Exceptions::ConfigurationError
        list_of_errors.concat(ex.list_of_errors)
      end

      begin
        session.validate!
      rescue ex : Amber::Exceptions::ConfigurationError
        list_of_errors.concat(ex.list_of_errors)
      end

      begin
        logging.validate!
      rescue ex : Amber::Exceptions::ConfigurationError
        list_of_errors.concat(ex.list_of_errors)
      end

      begin
        jobs.validate!
      rescue ex : Amber::Exceptions::ConfigurationError
        list_of_errors.concat(ex.list_of_errors)
      end

      begin
        mailer.validate!
      rescue ex : Amber::Exceptions::ConfigurationError
        list_of_errors.concat(ex.list_of_errors)
      end

      begin
        params.validate!
      rescue ex : Amber::Exceptions::ConfigurationError
        list_of_errors.concat(ex.list_of_errors)
      end

      begin
        security_headers.validate!
      rescue ex : Amber::Exceptions::ConfigurationError
        list_of_errors.concat(ex.list_of_errors)
      end

      begin
        websockets.validate!
      rescue ex : Amber::Exceptions::ConfigurationError
        list_of_errors.concat(ex.list_of_errors)
      end

      unless list_of_errors.empty?
        raise Amber::Exceptions::ConfigurationError.new(list_of_errors)
      end
    end
  end
end
