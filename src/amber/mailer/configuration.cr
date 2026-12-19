module Amber::Mailer
  # Configuration for the Amber mailer system.
  #
  # Manages adapter selection and SMTP connection settings. Uses a singleton
  # pattern to provide a single global configuration instance.
  #
  # ## Configuration
  #
  # ```
  # Amber::Mailer::Configuration.configure do |config|
  #   config.adapter = :smtp
  #   config.smtp_host = "smtp.example.com"
  #   config.smtp_port = 587
  #   config.smtp_username = "user@example.com"
  #   config.smtp_password = "secret"
  #   config.use_tls = true
  #   config.default_from = "noreply@example.com"
  #   config.helo_domain = "example.com"
  # end
  # ```
  #
  # ## Adapters
  #
  # Two built-in adapters are available:
  # - `:memory` - Stores emails in memory (default, ideal for testing)
  # - `:smtp` - Delivers emails via SMTP protocol
  #
  # Custom `DeliveryAdapter` implementations can be injected via
  # `config.custom_adapter = adapter` or registered under a symbol name via
  # `Amber::Mailer::Configuration.register_adapter`.
  class Configuration
    # Built-in `mailer.adapter` names that Amber can build from settings without
    # a registered adapter factory.
    LIST_OF_SETTINGS_ADAPTER_NAMES = ["memory", "smtp"]

    property adapter : Symbol = :memory
    property smtp_host : String = "localhost"
    property smtp_port : Int32 = 587
    property smtp_username : String? = nil
    property smtp_password : String? = nil
    property use_tls : Bool = true
    property use_implicit_tls : Bool = false
    property ca_certificates_file : String? = nil
    property default_from : String = "noreply@example.com"
    property helo_domain : String = "localhost"
    # Time allowed for opening the connection.
    property connect_timeout : Time::Span = 30.seconds
    # Time allowed for reading ordinary replies.
    property read_timeout : Time::Span = 5.minutes
    # Time allowed for writing to the server.
    property write_timeout : Time::Span = 5.minutes
    # Time allowed for reading the reply to the final DATA dot.
    property data_termination_timeout : Time::Span = 10.minutes
    getter custom_adapter : DeliveryAdapter? = nil

    @@instance : Configuration?
    @@instance_mutex = Mutex.new
    @@adapter_factories = {} of Symbol => Proc(Configuration, DeliveryAdapter)
    @@adapter_factories_mutex = Mutex.new

    # Assigns a custom `DeliveryAdapter` instance and selects `:custom` when
    # non-nil. Setting `nil` clears the instance without changing `adapter`.
    def custom_adapter=(adapter : DeliveryAdapter?) : DeliveryAdapter?
      @custom_adapter = adapter
      @adapter = :custom if adapter
      adapter
    end

    # Builds a mailer configuration from the typed `mailer:` settings section.
    #
    # Raises `Amber::Exceptions::ConfigurationError` when SMTP settings are
    # invalid or when `mailer.adapter` is neither a built-in name, `custom`,
    # nor a registered adapter factory.
    def self.from_settings(mailer_settings : Amber::Configuration::MailerConfig) : self
      mailer_settings.validate!
      adapter_symbol = resolve_settings_adapter(mailer_settings.adapter)

      configuration = new
      configuration.adapter = adapter_symbol
      configuration.default_from = mailer_settings.default_from
      configuration.smtp_host = mailer_settings.smtp.host
      configuration.smtp_port = mailer_settings.smtp.port
      configuration.smtp_username = mailer_settings.smtp.username
      configuration.smtp_password = mailer_settings.smtp.password
      configuration.use_tls = mailer_settings.smtp.use_tls
      configuration.use_implicit_tls = mailer_settings.smtp.use_implicit_tls
      configuration.ca_certificates_file = mailer_settings.smtp.ca_certificates_file
      configuration.helo_domain = mailer_settings.smtp.helo_domain
      configuration.connect_timeout = mailer_settings.smtp.connect_timeout.seconds
      configuration.read_timeout = mailer_settings.smtp.read_timeout.seconds
      configuration.write_timeout = mailer_settings.smtp.write_timeout.seconds
      configuration.data_termination_timeout = mailer_settings.smtp.data_termination_timeout.seconds
      configuration
    end

    # Returns the singleton configuration instance.
    #
    # On first read it is built from the `mailer:` section of the application
    # settings (including any `AMBER_MAILER_*` overrides), so code that changes
    # it afterward through `configure` takes precedence over YAML.
    #
    # Guarded by `@@instance_mutex` so concurrent threads initialize a single
    # shared instance.
    def self.instance : Configuration
      @@instance_mutex.synchronize do
        @@instance ||= from_settings(Amber.settings.mailer)
      end
    end

    # Replaces the singleton configuration instance directly. Setting `nil`
    # causes the next read of `.instance` to rebuild from `Amber.settings.mailer`.
    def self.instance=(config : Configuration?) : Configuration?
      @@instance_mutex.synchronize do
        @@instance = config
      end
    end

    # Registers a named `DeliveryAdapter` factory invoked when `adapter` matches
    # *name* in code or in YAML settings.
    #
    # Raises `ArgumentError` if *name* is a reserved built-in adapter (`:memory`
    # or `:smtp`).
    def self.register_adapter(name : Symbol, &factory : Configuration -> DeliveryAdapter) : Nil
      if name == :memory || name == :smtp
        raise ArgumentError.new("Cannot override built-in mailer adapter: :#{name}")
      end

      @@adapter_factories_mutex.synchronize do
        @@adapter_factories[name] = factory
      end
    end

    # Removes a previously registered `DeliveryAdapter` factory for *name*.
    def self.unregister_adapter(name : Symbol) : Nil
      @@adapter_factories_mutex.synchronize do
        @@adapter_factories.delete(name)
      end
    end

    # Yields the singleton configuration instance for modification.
    #
    # ```
    # Amber::Mailer::Configuration.configure do |config|
    #   config.adapter = :smtp
    # end
    # ```
    def self.configure(&) : Nil
      yield instance
    end

    # Resets the configuration to default values.
    #
    # Useful in tests to ensure a clean configuration state.
    def self.reset : Nil
      @@instance_mutex.synchronize do
        @@instance = Configuration.new
      end
    end

    # Builds a delivery adapter instance based on the current configuration.
    #
    # Returns a `MemoryAdapter` for `:memory`, an `SMTPAdapter` configured with
    # the current SMTP settings for `:smtp`, the assigned `custom_adapter` or
    # registered `:custom` factory for `:custom`, or the registered factory for
    # any other registered adapter symbol.
    #
    # Raises `ArgumentError` if `:custom` has no configured adapter/factory or
    # if the adapter symbol is not recognized.
    def build_adapter : DeliveryAdapter
      case @adapter
      when :memory
        MemoryAdapter.new
      when :smtp
        SMTPAdapter.new(
          host: @smtp_host,
          port: @smtp_port,
          username: @smtp_username,
          password: @smtp_password,
          use_tls: @use_tls,
          use_implicit_tls: @use_implicit_tls,
          ca_certificates_file: @ca_certificates_file,
          helo_domain: @helo_domain,
          connect_timeout: @connect_timeout,
          read_timeout: @read_timeout,
          write_timeout: @write_timeout,
          data_termination_timeout: @data_termination_timeout,
        )
      when :custom
        if adapter = @custom_adapter
          adapter
        elsif factory = adapter_factory(:custom)
          factory.call(self)
        else
          raise ArgumentError.new(
            "Custom mailer adapter is not configured. Assign `config.custom_adapter = ...` " \
            "or register one with `Amber::Mailer::Configuration.register_adapter(:custom) { ... }`."
          )
        end
      else
        if factory = adapter_factory(@adapter)
          factory.call(self)
        else
          raise ArgumentError.new(
            "Unknown mailer adapter: #{@adapter}. Available adapters: #{available_adapter_symbols_text}"
          )
        end
      end
    end

    private def adapter_factory(name : Symbol) : Proc(Configuration, DeliveryAdapter)?
      @@adapter_factories_mutex.synchronize do
        @@adapter_factories[name]?
      end
    end

    private def available_adapter_symbols_text : String
      list_of_names = [":memory", ":smtp", ":custom"]
      @@adapter_factories_mutex.synchronize do
        @@adapter_factories.each_key do |symbol|
          formatted = ":#{symbol}"
          list_of_names << formatted unless list_of_names.includes?(formatted)
        end
      end
      list_of_names.join(", ")
    end

    private def self.resolve_settings_adapter(adapter_name : String) : Symbol
      case adapter_name
      when "memory" then :memory
      when "smtp"   then :smtp
      when "custom" then :custom # `custom_adapter=` may come later, in an initializer
      else
        registered = nil
        available = LIST_OF_SETTINGS_ADAPTER_NAMES.dup
        @@adapter_factories_mutex.synchronize do
          @@adapter_factories.each_key do |symbol|
            name_text = symbol.to_s
            available << name_text unless available.includes?(name_text)
            registered = symbol if name_text == adapter_name
          end
        end
        return registered if registered

        raise Amber::Exceptions::ConfigurationError.new(
          "mailer.adapter #{adapter_name.inspect} is unknown; available: " \
          "#{available.join(", ")}. Register a custom adapter with " \
          "`Amber::Mailer::Configuration.register_adapter` or assign `config.custom_adapter = ...` in code."
        )
      end
    end
  end
end
