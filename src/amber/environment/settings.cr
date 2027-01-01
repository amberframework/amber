require "random/secure"
require "yaml"

module Amber::Environment
  class Settings
    include YAML::Serializable

    alias SettingValue = String | Int32 | Bool | Nil

    struct SMTPSettings
      include YAML::Serializable

      property host : String = "127.0.0.1"
      property port : Int32 = 1025
      property enabled : Bool = false
      property username : String = ""
      property password : String = ""
      property tls : Bool = false

      def initialize
      end

      def self.from_hash(settings = {} of String => SettingValue) : self
        i = new
        settings.each do |key, value|
          case key
          when "host"     then i.host = value.as(String) if value.is_a?(String)
          when "port"     then i.port = value.as(Int32) if value.is_a?(Int32)
          when "enabled"  then i.enabled = value.as(Bool) if value.is_a?(Bool)
          when "username" then i.username = value.as(String) if value.is_a?(String)
          when "password" then i.password = value.as(String) if value.is_a?(String)
          when "tls"      then i.tls = value.as(Bool) if value.is_a?(Bool)
          end
        end
        i
      end
    end

    property database_url : String = ""
    @host : String = "localhost"
    property name : String = "Amber_App"
    @port : Int32 = 3000
    @port_reuse : Bool = true
    @process_count : Int32 = 1
    @secret_key_base : String = ""
    property previous_secrets : Array(String) = [] of String
    property secrets : Hash(String, String) = {} of String => String
    @ssl_key_file : String?
    @ssl_cert_file : String?

    # Keep this load's TLS preferences until the first subsection lookup (decision 0091).
    # Reading `server` at load time would also snapshot unrelated flat
    # settings before the application's initializers can change them.
    @[YAML::Field(ignore: true)]
    @flat_ssl : Amber::Configuration::SSLConfig?

    @[YAML::Field(key: "logging")]
    property logging_config : Hash(String, String | Bool | Array(String)) = Logging::DEFAULTS

    @[YAML::Field(key: "auto_reload")]
    property? auto_reload : Bool = false

    @[YAML::Field(key: "session")]
    property session_config : Hash(String, Int32 | String) = {"key" => "amber.session", "store" => "signed_cookie", "expires" => 0, "adapter" => "memory"}

    # Backward compatibility setter
    def session=(value : Hash(String, Int32 | String))
      @session_config = value
    end

    @[YAML::Field(key: "pubsub")]
    property pubsub_config : Hash(String, String) = {"adapter" => "memory"}

    # Backward compatibility setter
    def pubsub=(value : Hash(String, String))
      @pubsub_config = value
    end

    property smtp : SMTPSettings = SMTPSettings.new

    # Request parameter limits from a V1-format file's `params:` mapping.
    @[YAML::Field(key: "params")]
    property params_config : Amber::Configuration::ParamsConfig = Amber::Configuration::ParamsConfig.new

    property pipes : Hash(String, Hash(String, Hash(String, String | Int32 | Bool | Nil))) = {"static" => {"headers" => {} of String => SettingValue}}

    # The backing AppConfig for V2 subsection accessors.
    # Built lazily from V1 properties or set directly from V2 YAML loading.
    @[YAML::Field(ignore: true)]
    @_app_config : Amber::Configuration::AppConfig?

    def initialize
      @secret_key_base = Random::Secure.urlsafe_base64(32)
    end

    # :nodoc:
    # Loads flat YAML or the development and test defaults with the server
    # overrides that apply to both.
    def self.load_flat(content : String) : Settings
      settings = from_yaml(content)
      Amber::Configuration::EnvOverride.fill_secret_key_base(settings)
      settings.load_flat_ssl
      settings
    end

    # Applies the variables to each freshly decoded flat file or fallback.
    # The two paths are readable even before the first subsection lookup.
    protected def load_flat_ssl : Nil
      ssl = Amber::Configuration::SSLConfig.new
      ssl.key_file = @ssl_key_file
      ssl.cert_file = @ssl_cert_file
      Amber::Configuration::EnvOverride.apply_server_ssl(ssl)
      @ssl_key_file = ssl.key_file
      @ssl_cert_file = ssl.cert_file
      @flat_ssl = ssl
    end

    # Returns the configured bind host, reading from `server.host` once the
    # backing `AppConfig` exists so programmatic `settings.server.host` updates
    # stay visible to callers reading `settings.host`.
    def host : String
      if app_config = @_app_config
        app_config.server.host
      else
        @host
      end
    end

    # Sets the bind host and mirrors it to `server.host` when the backing
    # `AppConfig` is already initialized.
    def host=(value : String) : String
      @host = value
      if app_config = @_app_config
        app_config.server.host = value
      end
      value
    end

    # Returns the configured bind port, reading from `server.port` once the
    # backing `AppConfig` exists.
    def port : Int32
      if app_config = @_app_config
        app_config.server.port
      else
        @port
      end
    end

    # Sets the bind port and mirrors it to `server.port` when the backing
    # `AppConfig` is already initialized.
    def port=(value : Int32) : Int32
      @port = value
      if app_config = @_app_config
        app_config.server.port = value
      end
      value
    end

    # Returns whether `SO_REUSEPORT` is enabled, reading from
    # `server.port_reuse` once the backing `AppConfig` exists.
    def port_reuse : Bool
      if app_config = @_app_config
        app_config.server.port_reuse
      else
        @port_reuse
      end
    end

    # Sets `port_reuse` and mirrors it to `server.port_reuse` when the backing
    # `AppConfig` is already initialized.
    def port_reuse=(value : Bool) : Bool
      @port_reuse = value
      if app_config = @_app_config
        app_config.server.port_reuse = value
      end
      value
    end

    # Returns the configured worker process count, reading from
    # `server.process_count` once the backing `AppConfig` exists.
    def process_count : Int32
      if app_config = @_app_config
        app_config.server.process_count
      else
        @process_count
      end
    end

    # Sets the worker process count and mirrors it to `server.process_count`
    # when the backing `AppConfig` is already initialized.
    def process_count=(value : Int32) : Int32
      @process_count = value
      if app_config = @_app_config
        app_config.server.process_count = value
      end
      value
    end

    # Signs and encrypts cookies in a process that has no configured secret.
    private RANDOM_SECRET_KEY_BASE = Random::Secure.urlsafe_base64(32)

    # Returns the secret that signs and encrypts cookies: the configured one,
    # reading from `server.secret_key_base` once the backing `AppConfig`
    # exists, or this process's random secret when none is configured, so the
    # key is never empty. `server.secret_key_base` stays as it was configured.
    # In production the server does not start on the random secret.
    def secret_key_base : String
      configured_secret = configured_secret_key_base
      configured_secret.blank? ? RANDOM_SECRET_KEY_BASE : configured_secret
    end

    # Returns whether a settings file, an `AMBER_*` variable or code set a
    # `secret_key_base` that is not blank.
    def has_a_configured_secret_key_base? : Bool
      !configured_secret_key_base.blank?
    end

    # An `AppConfig` assigned in code may have no secret of its own; the one
    # configured before it then stays in use.
    private def configured_secret_key_base : String
      if app_config = @_app_config
        app_config_secret = app_config.server.secret_key_base
        return app_config_secret unless app_config_secret.blank?
      end
      @secret_key_base
    end

    # Sets the application's secret key base and mirrors it to
    # `server.secret_key_base` when the backing `AppConfig` is already
    # initialized.
    def secret_key_base=(value : String) : String
      @secret_key_base = value
      if app_config = @_app_config
        app_config.server.secret_key_base = value
      end
      value
    end

    # Returns the configured TLS private key path, reading from
    # `server.ssl.key_file` once the backing `AppConfig` exists.
    def ssl_key_file : String?
      if app_config = @_app_config
        app_config.server.ssl.key_file
      else
        @ssl_key_file
      end
    end

    # Sets the TLS private key path and mirrors it to `server.ssl.key_file`
    # when the backing `AppConfig` is already initialized.
    def ssl_key_file=(value : String?) : String?
      @ssl_key_file = value
      if app_config = @_app_config
        app_config.server.ssl.key_file = value
      end
      value
    end

    # Returns the configured TLS certificate path, reading from
    # `server.ssl.cert_file` once the backing `AppConfig` exists.
    def ssl_cert_file : String?
      if app_config = @_app_config
        app_config.server.ssl.cert_file
      else
        @ssl_cert_file
      end
    end

    # Sets the TLS certificate path and mirrors it to `server.ssl.cert_file`
    # when the backing `AppConfig` is already initialized.
    def ssl_cert_file=(value : String?) : String?
      @ssl_cert_file = value
      if app_config = @_app_config
        app_config.server.ssl.cert_file = value
      end
      value
    end

    # Returns `true` when Amber itself terminates TLS, which is when both
    # `server.ssl` files are configured.
    def server_terminates_tls? : Bool
      !ssl_key_file.nil? && !ssl_cert_file.nil?
    end

    def session
      {
        :key             => @session_config["key"].to_s,
        :store           => session_store,
        :expires         => @session_config["expires"].to_i,
        :adapter         => @session_config["adapter"]?.try(&.to_s) || "memory",
        :max_age_seconds => session_max_age_seconds,
      }
    end

    # The `session.max_age_seconds` these settings hold, or its default.
    private def session_max_age_seconds : Int32
      configured_max_age = @session_config["max_age_seconds"]?
      return Amber::Configuration::SessionConfig::DEFAULT_MAX_AGE_SECONDS if configured_max_age.nil?

      configured_max_age.to_i
    end

    # The shortest `secret_key_base`, and the shortest entry of
    # `previous_secrets`, in bytes: the size of the keys they sign and
    # encrypt with.
    MINIMUM_SECRET_BYTESIZE = 32

    # Raises `Amber::Exceptions::ConfigurationError` naming each setting that
    # cannot protect a session: a configured `server.secret_key_base` or an
    # entry of `previous_secrets` shorter than `MINIMUM_SECRET_BYTESIZE`
    # bytes, or a `session` lifetime outside its range. `Amber::Server`
    # calls it before it forks or binds, after `config/settings.cr` ran.
    def check_session_and_secrets! : Nil
      list_of_errors = [] of String
      configured_secret = configured_secret_key_base
      if !configured_secret.blank? && configured_secret.bytesize < MINIMUM_SECRET_BYTESIZE
        list_of_errors << "server.secret_key_base must be at least #{MINIMUM_SECRET_BYTESIZE} bytes, got #{configured_secret.bytesize}"
      end
      previous_secrets.each_with_index do |previous_secret, index|
        next if previous_secret.bytesize >= MINIMUM_SECRET_BYTESIZE

        list_of_errors << "previous_secrets[#{index}] must be at least #{MINIMUM_SECRET_BYTESIZE} bytes, got #{previous_secret.bytesize}"
      end
      begin
        session_config_from_settings.validate!
      rescue error : Amber::Exceptions::ConfigurationError
        list_of_errors.concat(error.list_of_errors)
      end
      return if list_of_errors.empty?
      raise Amber::Exceptions::ConfigurationError.new(list_of_errors.first) if list_of_errors.size == 1

      raise Amber::Exceptions::ConfigurationError.new(list_of_errors)
    end

    # The typed session configuration these settings hold now, built from
    # the `session` mapping (which code may have replaced after loading).
    private def session_config_from_settings : Amber::Configuration::SessionConfig
      config = Amber::Configuration::SessionConfig.new
      config.key = @session_config["key"].to_s
      config.store = @session_config["store"].to_s
      config.expires = @session_config["expires"].to_i
      config.adapter = @session_config["adapter"]?.try(&.to_s) || "memory"
      config.max_age_seconds = session_max_age_seconds
      if max_memory_sessions = @session_config["max_memory_sessions"]?
        config.max_memory_sessions = max_memory_sessions.to_i
      end
      config
    end

    def pubsub
      {
        :adapter => @pubsub_config["adapter"]?.try(&.to_s) || "memory",
      }
    end

    def session_store
      case @session_config["store"].to_s
      when "signed_cookie" then :signed_cookie
      when "adapter"       then :adapter
      when "redis"         then :redis
      else
        :encrypted_cookie
      end
    end

    @_logging : Logging?

    def logging
      @_logging ||= Logging.new(@logging_config)
    end

    # Returns the jobs configuration: `Amber::Jobs.configuration`, the one
    # object the jobs system runs with, so a change made through it reaches
    # the workers, and setting `Amber::Jobs.configuration` (or `app_config=`)
    # is seen here too.
    def jobs : Amber::Jobs::Configuration
      Amber::Jobs.configuration
    end

    # -- V2 Subsection Accessors --
    # These provide the new structured API: Amber.settings.server, Amber.settings.mailer, etc.
    # They build a V2 AppConfig from V1 flat properties when needed.

    # Returns the typed server configuration.
    def server : Amber::Configuration::ServerConfig
      to_app_config.server
    end

    # Returns the typed database configuration.
    def database : Amber::Configuration::DatabaseConfig
      to_app_config.database
    end

    # Returns the typed session configuration.
    def session_v2 : Amber::Configuration::SessionConfig
      to_app_config.session
    end

    # Returns the typed pubsub configuration.
    def pubsub_v2 : Amber::Configuration::PubSubConfig
      to_app_config.pubsub
    end

    # Returns the typed logging configuration.
    def logging_v2 : Amber::Configuration::LoggingConfig
      to_app_config.logging
    end

    # Returns the typed jobs configuration.
    def jobs_v2 : Amber::Configuration::JobsConfig
      to_app_config.jobs
    end

    # Returns the typed mailer configuration.
    def mailer : Amber::Configuration::MailerConfig
      to_app_config.mailer
    end

    # Returns the typed static files configuration.
    def static : Amber::Configuration::StaticConfig
      to_app_config.static
    end

    # Returns the typed request parameter limits.
    def params : Amber::Configuration::ParamsConfig
      to_app_config.params
    end

    # Returns the typed security headers configuration read by
    # `Amber::Pipe::SecurityHeaders`.
    def security_headers : Amber::Configuration::SecurityHeadersConfig
      to_app_config.security_headers
    end

    # Returns the typed WebSocket handshake configuration read by
    # `Amber::WebSockets::HandshakeOrigin`.
    def websockets : Amber::Configuration::WebSocketsConfig
      to_app_config.websockets
    end

    # Returns the CSRF pipe's trusted origin settings.
    def csrf : Amber::Configuration::CSRFConfig
      to_app_config.csrf
    end

    # Returns the full AppConfig, building it from V1 properties if needed.
    def to_app_config : Amber::Configuration::AppConfig
      @_app_config ||= build_app_config_from_v1
    end

    # Sets the backing AppConfig directly. When it has jobs or mailer settings
    # (a `jobs:` or `mailer:` section in its YAML, or values changed in code),
    # this also rebuilds `Amber::Jobs.configuration` and
    # `Amber::Mailer::Configuration.instance` from them, on any `Settings`,
    # replacing changes made in code. Without those sections, the existing
    # subsystem configurations stay as they are. Workers already running keep
    # the configuration they started with.
    #
    # When *config* has no `server.secret_key_base`, `secret_key_base` keeps the
    # secret configured before. The host, port, process count and TLS files come
    # from *config*.
    #
    # The settings are copied here, so later changes to `jobs_v2` or `mailer`
    # do not reach the running subsystem. `AMBER_JOBS_*` and `AMBER_MAILER_*`
    # variables apply to settings files as they load, not to a config assigned
    # in code.
    #
    # Raises `Amber::Exceptions::ConfigurationError` when either the `jobs:` or
    # `mailer:` section cannot run (see `Amber::Jobs::Configuration.from_settings`
    # and `Amber::Mailer::Configuration.from_settings`); the settings and both
    # subsystem configurations then stay as they were.
    def app_config=(config : Amber::Configuration::AppConfig) : Amber::Configuration::AppConfig
      jobs_configuration = Amber::Jobs::Configuration.from_settings(config.jobs) if config.has_jobs_settings?
      mailer_configuration = Amber::Mailer::Configuration.from_settings(config.mailer) if config.has_mailer_settings?
      @secret_key_base = configured_secret_key_base
      @_app_config = config
      Amber::Jobs.configuration = jobs_configuration if jobs_configuration
      Amber::Mailer::Configuration.instance = mailer_configuration if mailer_configuration
      config
    end

    # Backs these settings with a loaded V2 file. Unlike `app_config=` it
    # leaves existing `Amber::Jobs.configuration` and
    # `Amber::Mailer::Configuration.instance` values alone: `Amber.settings`
    # loads on first use, which can come after code has configured them.
    protected def loaded_app_config=(config : Amber::Configuration::AppConfig)
      @_app_config = config
    end

    # Retrieve a registered custom configuration section by key and type.
    def custom(key : Symbol, type : T.class) : T forall T
      to_app_config.custom(key, type)
    end

    # Build an AppConfig from V1 flat properties.
    private def build_app_config_from_v1 : Amber::Configuration::AppConfig
      config = Amber::Configuration::AppConfig.new
      config.name = @name
      config.params = @params_config

      config.server.host = @host
      config.server.port = @port
      config.server.port_reuse = @port_reuse
      config.server.process_count = @process_count
      config.server.secret_key_base = @secret_key_base
      if ssl = @flat_ssl
        config.server.ssl = ssl
      end
      # Code may have changed or cleared either path since the file loaded.
      config.server.ssl.key_file = @ssl_key_file
      config.server.ssl.cert_file = @ssl_cert_file

      config.database.url = @database_url

      config.session = session_config_from_settings

      config.pubsub.adapter = @pubsub_config["adapter"]?.try(&.to_s) || "memory"

      logging_val = @logging_config
      config.logging.severity = logging_val["severity"]?.try(&.to_s) || "debug"
      colorize_value = logging_val["colorize"]?
      config.logging.colorize = colorize_value.is_a?(Bool) ? colorize_value : true
      config.logging.color = logging_val["color"]?.try(&.to_s) || "light_cyan"
      if filter = logging_val["filter"]?
        config.logging.filter = filter.as(Array(String))
      end
      if skip = logging_val["skip"]?
        config.logging.skip = skip.as(Array(String))
      end

      config.secrets = @secrets

      # Map static pipe headers
      if static_pipe = @pipes.dig?("static", "headers")
        headers = {} of String => String
        static_pipe.each do |k, v|
          headers[k] = v.to_s if v
        end
        config.static.headers = headers
      end

      config
    end
  end
end
