require "levenshtein"

module Amber::Configuration
  module EnvOverride
    # Apply environment variable overrides to an AppConfig instance,
    # checking for AMBER_{SECTION}_{KEY} environment variables for each
    # property in each subsection.
    #
    # Environment variables always take highest priority, overriding
    # both YAML file values and compiled-in defaults.
    #
    # Raises `Amber::Exceptions::ConfigurationError` naming the variable and
    # quoting its value when a numeric variable holds text that is not a
    # number of the setting's type: not a whole number, one past the type's
    # range, or a float that is not finite.
    def self.apply_all(config : AppConfig) : AppConfig
      # Top-level
      if env_val = ENV["AMBER_NAME"]?
        config.name = env_val
      end

      # Server section
      apply_server(config.server)

      # Server SSL sub-section
      apply_server_ssl(config.server.ssl)

      # Server HTTP/2 sub-section
      apply_server_http2(config.server.http2)

      # Server request slots sub-section
      apply_server_request_slots(config.server.request_slots)

      # Database section
      apply_database(config.database)

      # Session section
      apply_session(config.session)

      # PubSub section
      apply_pubsub(config.pubsub)

      # Logging section
      apply_logging(config.logging)

      # Jobs section
      apply_jobs(config.jobs)

      # Mailer section
      apply_mailer(config.mailer)

      # Mailer SMTP sub-section
      apply_mailer_smtp(config.mailer.smtp)
      apply_smtp_timeouts(config.mailer.smtp, ENV)

      # Request parameter limits
      apply_params(config.params)

      # Security headers section
      apply_security_headers(config.security_headers)

      # Registered custom sections, including credentials sections
      apply_custom(config)

      config
    end

    # Apply `AMBER_{SECTION}_{KEY}` overrides to every registered custom
    # section in *config*, loaded or not, the same way the built-in sections are
    # overridden. Nested sections extend the name, as with
    # `AMBER_SERVER_SSL_KEY_FILE`: `AMBER_{SECTION}_{SUBSECTION}_{KEY}`,
    # and a nested section that is nil or absent is created to hold it.
    #
    # Section and key names are upper-cased, and any character other than a
    # letter or digit becomes `_`. Values follow the field's type, as in the
    # built-in pass: `String` fields keep the text as given (an empty value
    # stays empty), `Bool` fields accept `true`, `1` or `yes`, `Float` fields
    # accept any number, and other fields read the value as a plain YAML
    # scalar, so `8080` fills an `Int32`. A `Hash` field takes a variable for
    # each key it already has, `AMBER_{SECTION}_{FIELD}_{KEY}`; the
    # environment cannot add keys to it.
    #
    # The section is rebuilt from its raw YAML: the mapping in the
    # environment file, the values read for a credentials section, or, when
    # neither exists, the registered default written as YAML. The result is
    # stored back only when a variable was applied, after it has been read
    # as the section's type.
    #
    # Raises `Amber::Exceptions::ConfigurationError` naming the variable when
    # its value does not fit the field's type. The value itself is left out
    # of the message because it may be a secret.
    def self.apply_custom(config : AppConfig) : Nil
      Amber::Configuration.custom_config_defaults.each_key do |section|
        list_of_fields = Amber::Configuration.custom_config_fields(section)
        next unless list_of_fields

        prefix = "AMBER_#{env_name(section)}"
        # Most sections have no variable set; leave their YAML untouched.
        # Only a variable that names one of the section's fields counts, so
        # an unrelated variable sharing the prefix never writes the default.
        list_of_prefixed_variables = ENV.keys.select(&.starts_with?("#{prefix}_"))
        field_named = field_variable_set?(prefix, list_of_fields, list_of_prefixed_variables, count_mapping_keys: false)
        unless field_named
          # A variable under a `Hash` field's name counts only when the
          # field holds that key, which only the section's YAML can tell.
          next unless field_variable_set?(prefix, list_of_fields, list_of_prefixed_variables, count_mapping_keys: true)
        end

        loaded_yaml = config.custom_configs[section]?
        base_yaml = loaded_yaml || registered_default_yaml(section, raise_on_failure: field_named)
        # A default that cannot be written leaves nothing for a Hash key
        # variable to override; the section stays as registered.
        next unless base_yaml

        mapping = mapping_of(base_yaml)
        list_of_applied_variables = [] of String
        apply_to_mapping(mapping, prefix, list_of_fields, list_of_applied_variables)
        next if list_of_applied_variables.empty?

        section_yaml = YAML.build { |builder| mapping.to_yaml(builder) }
        begin
          Amber::Configuration.check_custom_yaml(section, section_yaml)
        rescue Exception
          # Any error from reading the section as its type, whether from YAML
          # or from the type's own converter or `after_initialize`, can quote
          # the value, so it is replaced, not chained.
          raise Amber::Exceptions::ConfigurationError.new(
            "#{list_of_applied_variables.join(", ")}: value does not fit the field type in the #{section} section"
          )
        end
        config.custom_configs[section] = section_yaml
      end
    end

    # Returns true when one of *list_of_variables* names a field of the
    # section: a field's own variable or a variable of a nested section's
    # field. With *count_mapping_keys*, a variable that starts with a `Hash`
    # field's name counts too, since it may name one of the field's keys.
    private def self.field_variable_set?(prefix : String, list_of_fields : Array(SectionField),
                                         list_of_variables : Array(String), *, count_mapping_keys : Bool) : Bool
      list_of_fields.any? do |field|
        variable = "#{prefix}_#{env_name(field.key)}"
        if field.value_kind.section?
          field_variable_set?(variable, field.list_of_fields, list_of_variables, count_mapping_keys: count_mapping_keys)
        elsif field.value_kind.mapping?
          count_mapping_keys && list_of_variables.any?(&.starts_with?("#{variable}_"))
        else
          list_of_variables.includes?(variable)
        end
      end
    end

    private def self.mapping_of(section_yaml : String) : YAML::Nodes::Mapping
      YAML::Nodes.parse(section_yaml).nodes.first?.as?(YAML::Nodes::Mapping) || YAML::Nodes::Mapping.new
    end

    # Writes a section's registered default as YAML. A converter's `to_yaml`
    # can quote the default's value, so its error is replaced, not chained.
    # With *raise_on_failure* false, a failure returns nil instead.
    private def self.registered_default_yaml(section : String, *, raise_on_failure : Bool) : String?
      Amber::Configuration.custom_default_yaml(section)
    rescue Exception
      return unless raise_on_failure
      raise Amber::Exceptions::ConfigurationError.new(
        "The registered default of the #{section} section could not be written as YAML"
      )
    end

    # Overwrites or adds each field of *mapping* that has a matching
    # environment variable, then recurses into nested sections, creating a
    # nested mapping only when a variable inside it is set.
    private def self.apply_to_mapping(mapping : YAML::Nodes::Mapping, prefix : String,
                                      list_of_fields : Array(SectionField), list_of_applied_variables : Array(String)) : Nil
      list_of_fields.each do |field|
        variable = "#{prefix}_#{env_name(field.key)}"
        value_index = index_of_value(mapping, field.key)
        existing_value = value_index ? mapping.nodes[value_index] : nil

        if field.value_kind.section?
          nested_mapping = existing_value.as?(YAML::Nodes::Mapping)
          created_mapping = nested_mapping.nil?
          nested_mapping ||= YAML::Nodes::Mapping.new
          applied_before = list_of_applied_variables.size
          apply_to_mapping(nested_mapping, variable, field.list_of_fields, list_of_applied_variables)
          if created_mapping && list_of_applied_variables.size > applied_before
            set_value(mapping, field.key, value_index, nested_mapping)
          end
        elsif field.value_kind.mapping?
          # A `Hash` field: each key it already holds takes a variable.
          if existing_value.is_a?(YAML::Nodes::Mapping)
            apply_to_mapping(existing_value, variable, fields_of_entries(existing_value, field.entry_kind), list_of_applied_variables)
          end
        elsif override = ENV[variable]?
          # Any other field takes its own variable whatever the YAML holds
          # there, so a malformed value cannot hide the override.
          set_value(mapping, field.key, value_index, override_node(field.value_kind, variable, override))
          list_of_applied_variables << variable
        end
      end
    end

    # Turns an environment value into a scalar the field's type accepts.
    private def self.override_node(value_kind : SectionField::Kind, variable : String, value : String) : YAML::Nodes::Scalar
      if value_kind.text?
        # Quoted, so "", "null" and "true" stay that text in a String field.
        scalar(value, YAML::ScalarStyle::DOUBLE_QUOTED)
      elsif value_kind.flag?
        scalar(parse_bool(value).to_s, YAML::ScalarStyle::PLAIN)
      elsif value_kind.decimal?
        number = value.to_f?
        unless number
          raise Amber::Exceptions::ConfigurationError.new("#{variable}: value is not a number")
        end
        scalar(number.to_s, YAML::ScalarStyle::PLAIN)
      else
        scalar(value, YAML::ScalarStyle::PLAIN)
      end
    end

    private def self.scalar(value : String, style : YAML::ScalarStyle) : YAML::Nodes::Scalar
      node = YAML::Nodes::Scalar.new(value)
      node.style = style
      node
    end

    private def self.set_value(mapping : YAML::Nodes::Mapping, key : String, value_index : Int32?, value : YAML::Nodes::Node) : Nil
      if value_index
        mapping.nodes[value_index] = value
      else
        mapping[YAML::Nodes::Scalar.new(key)] = value
      end
    end

    private def self.index_of_value(mapping : YAML::Nodes::Mapping, key : String) : Int32?
      mapping.nodes.each_slice(2).with_index do |(key_node, _value_node), pair_index|
        if key_node.is_a?(YAML::Nodes::Scalar) && key_node.value == key
          return pair_index * 2 + 1
        end
      end
      nil
    end

    # Describes each key a `Hash` field holds as a field of the Hash's value
    # kind, so its variable converts the way a field of that type does.
    private def self.fields_of_entries(mapping : YAML::Nodes::Mapping, entry_kind : SectionField::Kind) : Array(SectionField)
      list_of_fields = [] of SectionField
      mapping.nodes.each_slice(2) do |(key_node, _value_node)|
        if key_node.is_a?(YAML::Nodes::Scalar)
          list_of_fields << SectionField.new(key_node.value, entry_kind)
        end
      end
      list_of_fields
    end

    private def self.env_name(name : String) : String
      name.upcase.gsub { |char| (char.ascii_uppercase? || char.ascii_number?) ? char : '_' }
    end

    private def self.apply_server(config : ServerConfig) : Nil
      if v = ENV["AMBER_SERVER_HOST"]?
        config.host = v
      end
      if v = ENV["AMBER_SERVER_PORT"]?
        written = written_whole_number("AMBER_SERVER_PORT", v, 1_i64, UInt16::MAX.to_i64)
        config.port = ServerConfig.port_within_range(written)
      end
      if v = ENV["AMBER_SERVER_PORT_REUSE"]?
        config.port_reuse = parse_bool(v)
      end
      if v = ENV["AMBER_SERVER_PROCESS_COUNT"]?
        config.process_count = int32_override("AMBER_SERVER_PROCESS_COUNT", v)
      end
      # A blank variable keeps the secret from the settings file.
      if (v = ENV["AMBER_SERVER_SECRET_KEY_BASE"]?) && !v.blank?
        config.secret_key_base = v
      end
      if v = ENV["AMBER_SERVER_TRUSTED_PROXIES"]?
        # Comma-separated; an empty value trusts no proxy at all.
        config.trusted_proxies = v.split(',').map(&.strip).reject(&.empty?)
      end
      if v = ENV["AMBER_SERVER_TRUSTED_PROXY_HEADERS"]?
        config.trusted_proxy_headers = v.strip
      end
      if v = ENV["AMBER_SERVER_GC_INITIAL_HEAP_MIB"]?
        config.gc_initial_heap_mib = int32_override("AMBER_SERVER_GC_INITIAL_HEAP_MIB", v)
      end
      if v = ENV["AMBER_SERVER_TCP_NODELAY"]?
        config.tcp_nodelay = parse_bool(v)
      end
      if v = ENV["AMBER_SERVER_UNIX_SOCKET"]?
        config.unix_socket = v.empty? ? nil : v
      end
      if v = ENV["AMBER_SERVER_LISTEN_BACKLOG"]?
        written = written_whole_number("AMBER_SERVER_LISTEN_BACKLOG", v, 1_i64, UInt16::MAX.to_i64)
        config.listen_backlog = ServerConfig.listen_backlog_within_range(written)
      end
      if v = ENV["AMBER_SERVER_MAX_CONNECTIONS"]?
        written = written_whole_number("AMBER_SERVER_MAX_CONNECTIONS", v, 0_i64, ServerConfig::LARGEST_MAX_CONNECTIONS.to_i64)
        config.max_connections = ServerConfig.max_connections_within_range(written)
      end
      if v = ENV["AMBER_SERVER_GC_FREE_SPACE_DIVISOR"]?
        config.gc_free_space_divisor = int32_override("AMBER_SERVER_GC_FREE_SPACE_DIVISOR", v)
      end
      if v = ENV["AMBER_SERVER_GC_MAX_HEAP_MIB"]?
        config.gc_max_heap_mib = int32_override("AMBER_SERVER_GC_MAX_HEAP_MIB", v)
      end
      if v = ENV["AMBER_SERVER_GC_INCREMENTAL"]?
        config.gc_incremental = parse_bool(v)
      end
      if v = ENV["AMBER_SERVER_GC_PAUSE_TARGET_MS"]?
        config.gc_pause_target_ms = int32_override("AMBER_SERVER_GC_PAUSE_TARGET_MS", v)
      end
      if v = ENV["AMBER_SERVER_KEEP_ALIVE_TIMEOUT_SECONDS"]?
        config.keep_alive_timeout_seconds = int32_override("AMBER_SERVER_KEEP_ALIVE_TIMEOUT_SECONDS", v)
      end
      if v = ENV["AMBER_SERVER_KEEP_ALIVE_TIMEOUT_UNDER_PRESSURE_SECONDS"]?
        config.keep_alive_timeout_under_pressure_seconds = int32_override("AMBER_SERVER_KEEP_ALIVE_TIMEOUT_UNDER_PRESSURE_SECONDS", v)
      end
      if v = ENV["AMBER_SERVER_REQUEST_HEAD_TIMEOUT_SECONDS"]?
        config.request_head_timeout_seconds = int32_override("AMBER_SERVER_REQUEST_HEAD_TIMEOUT_SECONDS", v)
      end
      if v = ENV["AMBER_SERVER_REQUEST_BODY_TIMEOUT_SECONDS"]?
        config.request_body_timeout_seconds = int32_override("AMBER_SERVER_REQUEST_BODY_TIMEOUT_SECONDS", v)
      end
      if v = ENV["AMBER_SERVER_WRITE_TIMEOUT_SECONDS"]?
        config.write_timeout_seconds = int32_override("AMBER_SERVER_WRITE_TIMEOUT_SECONDS", v)
      end
    end

    # :nodoc:
    # Applies the HTTPS listener's environment variables to *config* in
    # both settings formats and when starting on the defaults.
    def self.apply_server_ssl(config : SSLConfig) : Nil
      if v = ENV["AMBER_SERVER_SSL_KEY_FILE"]?
        config.key_file = v
      end
      if v = ENV["AMBER_SERVER_SSL_CERT_FILE"]?
        config.cert_file = v
      end
      if v = ENV["AMBER_SERVER_SSL_CIPHER_SUITES"]?
        # Comma-separated, most preferred first.
        config.list_of_cipher_suites = v.split(',').map(&.strip).reject(&.empty?)
      end
      if v = ENV["AMBER_SERVER_SSL_KEY_EXCHANGE_GROUPS"]?
        config.list_of_key_exchange_groups = v.split(',').map(&.strip).reject(&.empty?)
      end
      if v = ENV["AMBER_SERVER_SSL_SESSION_TICKET_COUNT"]?
        config.session_ticket_count = int32_override("AMBER_SERVER_SSL_SESSION_TICKET_COUNT", v)
      end
    end

    private def self.apply_server_http2(config : HTTP2Config) : Nil
      if v = ENV["AMBER_SERVER_HTTP2_ENABLED"]?
        config.enabled = parse_bool(v)
      end
      if v = ENV["AMBER_SERVER_HTTP2_H2C"]?
        config.serves_h2c = parse_bool(v)
      end
      if v = ENV["AMBER_SERVER_HTTP2_EXTENDED_CONNECT"]?
        config.allows_extended_connect = parse_bool(v)
      end
      if v = ENV["AMBER_SERVER_HTTP2_LIMITS"]?
        config.limits = v.strip
      end
      if v = ENV["AMBER_SERVER_HTTP2_MAX_CONCURRENT_STREAMS"]?
        config.max_concurrent_streams = int32_override("AMBER_SERVER_HTTP2_MAX_CONCURRENT_STREAMS", v)
      end
      if v = ENV["AMBER_SERVER_HTTP2_INITIAL_WINDOW_SIZE"]?
        config.initial_window_size = HTTP2Config.check_written_byte_count!("initial_window_size", v, 1_u32)
      end
      if v = ENV["AMBER_SERVER_HTTP2_CONNECTION_WINDOW_SIZE"]?
        config.connection_window_size = HTTP2Config.check_written_byte_count!("connection_window_size", v, HTTP2Config::SMALLEST_CONNECTION_WINDOW_SIZE)
      end
      if v = ENV["AMBER_SERVER_HTTP2_MAX_STREAMS_PER_CONNECTION"]?
        config.max_streams_per_connection = int32_override("AMBER_SERVER_HTTP2_MAX_STREAMS_PER_CONNECTION", v)
      end
      if v = ENV["AMBER_SERVER_HTTP2_HEADER_TABLE_SIZE"]?
        config.header_table_size = int32_override("AMBER_SERVER_HTTP2_HEADER_TABLE_SIZE", v)
      end
      if v = ENV["AMBER_SERVER_HTTP2_MAX_HEADER_LIST_BYTES"]?
        config.max_header_list_bytes = HTTP2Config.check_written_byte_count!("max_header_list_bytes", v, 1_u32)
      end
      if v = ENV["AMBER_SERVER_HTTP2_PREFACE_TIMEOUT_SECONDS"]?
        config.preface_timeout_seconds = float_override("AMBER_SERVER_HTTP2_PREFACE_TIMEOUT_SECONDS", v)
      end
      if v = ENV["AMBER_SERVER_HTTP2_IDLE_TIMEOUT_SECONDS"]?
        config.idle_timeout_seconds = float_override("AMBER_SERVER_HTTP2_IDLE_TIMEOUT_SECONDS", v)
      end
      if v = ENV["AMBER_SERVER_HTTP2_HEADER_TIMEOUT_SECONDS"]?
        config.header_timeout_seconds = float_override("AMBER_SERVER_HTTP2_HEADER_TIMEOUT_SECONDS", v)
      end
      if v = ENV["AMBER_SERVER_HTTP2_PING_TIMEOUT_SECONDS"]?
        config.ping_timeout_seconds = float_override("AMBER_SERVER_HTTP2_PING_TIMEOUT_SECONDS", v)
      end
      if v = ENV["AMBER_SERVER_HTTP2_DRAIN_TIMEOUT_SECONDS"]?
        config.drain_timeout_seconds = float_override("AMBER_SERVER_HTTP2_DRAIN_TIMEOUT_SECONDS", v)
      end
    end

    private def self.apply_server_request_slots(config : RequestSlotsConfig) : Nil
      if v = ENV["AMBER_SERVER_REQUEST_SLOTS_ENABLED"]?
        config.enabled = parse_bool(v)
      end
      if v = ENV["AMBER_SERVER_REQUEST_SLOTS_COUNT"]?
        written = written_whole_number("AMBER_SERVER_REQUEST_SLOTS_COUNT", v, 1_i64, Amber::Server::RequestSlotPool::MAX_COUNT.to_i64)
        config.count = RequestSlotsConfig.count_within_range(written)
      end
      if v = ENV["AMBER_SERVER_REQUEST_SLOTS_BUFFER_BYTESIZE"]?
        written = written_whole_number("AMBER_SERVER_REQUEST_SLOTS_BUFFER_BYTESIZE", v, RequestSlotsConfig::MIN_BUFFER_BYTESIZE.to_i64, RequestSlotsConfig::MAX_BUFFER_BYTESIZE.to_i64)
        config.buffer_bytesize = RequestSlotsConfig.buffer_bytesize_within_range(written)
      end
      if v = ENV["AMBER_SERVER_REQUEST_SLOTS_TRIM_INTERVAL_SECONDS"]?
        config.trim_interval_seconds = float_override("AMBER_SERVER_REQUEST_SLOTS_TRIM_INTERVAL_SECONDS", v)
      end
      if v = ENV["AMBER_SERVER_REQUEST_SLOTS_POISON_ON_RELEASE"]?
        config.poison_on_release = parse_bool(v)
      end
    end

    private def self.apply_database(config : DatabaseConfig) : Nil
      if v = ENV["AMBER_DATABASE_URL"]?
        config.url = v
      elsif v = ENV["DATABASE_URL"]?
        # DATABASE_URL is the ecosystem convention used by Grant, Micrate,
        # managed databases, and the generated Amber V2 application. Keep the
        # Amber-prefixed form as the explicit higher-priority override.
        config.url = v
      end
    end

    private def self.apply_session(config : SessionConfig) : Nil
      if v = ENV["AMBER_SESSION_KEY"]?
        config.key = v
      end
      if v = ENV["AMBER_SESSION_STORE"]?
        config.store = v
      end
      if v = ENV["AMBER_SESSION_EXPIRES"]?
        config.expires = int32_override("AMBER_SESSION_EXPIRES", v)
      end
      if v = ENV["AMBER_SESSION_ADAPTER"]?
        config.adapter = v
      end
      if v = ENV["AMBER_SESSION_MAX_AGE_SECONDS"]?
        config.max_age_seconds = int32_override("AMBER_SESSION_MAX_AGE_SECONDS", v)
      end
      if v = ENV["AMBER_SESSION_MAX_MEMORY_SESSIONS"]?
        config.max_memory_sessions = int32_override("AMBER_SESSION_MAX_MEMORY_SESSIONS", v)
      end
    end

    private def self.apply_pubsub(config : PubSubConfig) : Nil
      if v = ENV["AMBER_PUBSUB_ADAPTER"]?
        config.adapter = v
      end
    end

    private def self.apply_logging(config : LoggingConfig) : Nil
      if v = ENV["AMBER_LOGGING_SEVERITY"]?
        config.severity = v
      end
      if v = ENV["AMBER_LOGGING_COLORIZE"]?
        config.colorize = parse_bool(v)
      end
      if v = ENV["AMBER_LOGGING_COLOR"]?
        config.color = v
      end
    end

    private def self.apply_jobs(config : JobsConfig) : Nil
      if v = ENV["AMBER_JOBS_ADAPTER"]?
        config.adapter = v
      end
      if v = ENV["AMBER_JOBS_WORKERS"]?
        config.workers = int32_override("AMBER_JOBS_WORKERS", v)
      end
      if v = ENV["AMBER_JOBS_WORK_STEALING"]?
        config.work_stealing = parse_bool(v)
      end
      if v = ENV["AMBER_JOBS_POLLING_INTERVAL_SECONDS"]?
        config.polling_interval_seconds = float_override("AMBER_JOBS_POLLING_INTERVAL_SECONDS", v)
      end
      if v = ENV["AMBER_JOBS_SCHEDULER_INTERVAL_SECONDS"]?
        config.scheduler_interval_seconds = float_override("AMBER_JOBS_SCHEDULER_INTERVAL_SECONDS", v)
      end
      if v = ENV["AMBER_JOBS_AUTO_START"]?
        config.auto_start = parse_bool(v)
      end
      if v = ENV["AMBER_JOBS_MAX_RETAINED_JOBS"]?
        # A number outside 1 to the limit reaches the setting's own range
        # check, which names `jobs.max_retained_jobs` as the YAML path does.
        written = written_whole_number("AMBER_JOBS_MAX_RETAINED_JOBS", v, 1_i64, Amber::Jobs::MemoryQueueAdapter::MAX_RETAINED_JOBS_LIMIT.to_i64)
        config.max_retained_jobs = JobsConfig.check_written_max_retained_jobs!(written)
      end
    end

    private def self.apply_mailer(config : MailerConfig) : Nil
      if v = ENV["AMBER_MAILER_ADAPTER"]?
        config.adapter = v
      end
      if v = ENV["AMBER_MAILER_DEFAULT_FROM"]?
        config.default_from = v
      end
    end

    private def self.apply_mailer_smtp(config : SMTPConfig) : Nil
      if v = ENV["AMBER_MAILER_SMTP_HOST"]?
        config.host = v
      end
      if v = ENV["AMBER_MAILER_SMTP_PORT"]?
        config.port = int32_override("AMBER_MAILER_SMTP_PORT", v)
      end
      if v = ENV["AMBER_MAILER_SMTP_USERNAME"]?
        config.username = v
      end
      if v = ENV["AMBER_MAILER_SMTP_PASSWORD"]?
        config.password = v
      end
      # A typo in either of these must not turn encryption off, so a value
      # that is neither true nor false stops the boot.
      config.use_tls = strict_bool_override("AMBER_MAILER_SMTP_USE_TLS", config.use_tls)
      config.use_implicit_tls = strict_bool_override("AMBER_MAILER_SMTP_USE_IMPLICIT_TLS", config.use_implicit_tls)
      if v = ENV["AMBER_MAILER_SMTP_CA_CERTIFICATES_FILE"]?
        config.ca_certificates_file = v
      end
      if v = ENV["AMBER_MAILER_SMTP_HELO_DOMAIN"]?
        config.helo_domain = v
      end
    end

    private def self.apply_smtp_timeouts(config : SMTPConfig, environment : ENV.class) : Nil
      if value = environment["AMBER_MAILER_SMTP_CONNECT_TIMEOUT"]?
        config.connect_timeout = float_override("AMBER_MAILER_SMTP_CONNECT_TIMEOUT", value)
      end
      if value = environment["AMBER_MAILER_SMTP_READ_TIMEOUT"]?
        config.read_timeout = float_override("AMBER_MAILER_SMTP_READ_TIMEOUT", value)
      end
      if value = environment["AMBER_MAILER_SMTP_WRITE_TIMEOUT"]?
        config.write_timeout = float_override("AMBER_MAILER_SMTP_WRITE_TIMEOUT", value)
      end
      if value = environment["AMBER_MAILER_SMTP_DATA_TERMINATION_TIMEOUT"]?
        config.data_termination_timeout = float_override("AMBER_MAILER_SMTP_DATA_TERMINATION_TIMEOUT", value)
      end
    end

    # Applies `AMBER_PARAMS_*` overrides. Public so the V1 settings path can
    # apply the same overrides to its parameter limits. Limits outside their
    # range in `ParamsConfig::RANGES` raise one
    # `Amber::Exceptions::ConfigurationError` that lists them all.
    def self.apply_params(config : ParamsConfig) : Nil
      list_of_errors = [] of String
      if v = ENV["AMBER_PARAMS_MAX_ARRAY_INDEX"]?
        apply_param_limit(list_of_errors, "max_array_index", int32_override("AMBER_PARAMS_MAX_ARRAY_INDEX", v).to_i64) { |limit| config.max_array_index = limit.to_u32 }
      end
      if v = ENV["AMBER_PARAMS_MAX_ARRAY_INDEX_GAP"]?
        apply_param_limit(list_of_errors, "max_array_index_gap", int32_override("AMBER_PARAMS_MAX_ARRAY_INDEX_GAP", v).to_i64) { |limit| config.max_array_index_gap = limit.to_u32 }
      end
      if v = ENV["AMBER_PARAMS_MAX_ARRAY_PADDING"]?
        apply_param_limit(list_of_errors, "max_array_padding", int32_override("AMBER_PARAMS_MAX_ARRAY_PADDING", v).to_i64) { |limit| config.max_array_padding = limit.to_u32 }
      end
      if v = ENV["AMBER_PARAMS_MAX_PARAMS"]?
        apply_param_limit(list_of_errors, "max_params", int32_override("AMBER_PARAMS_MAX_PARAMS", v).to_i64) { |limit| config.max_params = limit.to_u32 }
      end
      if v = ENV["AMBER_PARAMS_MAX_NESTING_DEPTH"]?
        apply_param_limit(list_of_errors, "max_nesting_depth", int32_override("AMBER_PARAMS_MAX_NESTING_DEPTH", v).to_i64) { |limit| config.max_nesting_depth = limit.to_u16 }
      end
      if v = ENV["AMBER_PARAMS_ACCEPTS_ENCODED_REQUEST_BODIES"]?
        config.accepts_encoded_request_bodies = parse_bool(v)
      end
      apply_params_sizes(config, list_of_errors)
      ParamsConfig.refuse_limits!(list_of_errors)
    end

    private def self.apply_params_sizes(config : ParamsConfig, list_of_errors : Array(String)) : Nil
      if v = ENV["AMBER_PARAMS_MAX_KEY_BYTES"]?
        apply_param_limit(list_of_errors, "max_key_bytes", int32_override("AMBER_PARAMS_MAX_KEY_BYTES", v).to_i64) { |limit| config.max_key_bytes = limit.to_u32 }
      end
      if v = ENV["AMBER_PARAMS_MAX_VALUE_BYTES"]?
        apply_param_limit(list_of_errors, "max_value_bytes", int32_override("AMBER_PARAMS_MAX_VALUE_BYTES", v).to_i64) { |limit| config.max_value_bytes = limit.to_u32 }
      end
      if v = ENV["AMBER_PARAMS_MAX_FORM_BODY_BYTES"]?
        apply_param_limit(list_of_errors, "max_form_body_bytes", int32_override("AMBER_PARAMS_MAX_FORM_BODY_BYTES", v).to_i64) { |limit| config.max_form_body_bytes = limit.to_u32 }
      end
      if v = ENV["AMBER_PARAMS_MAX_PART_HEADER_BYTES"]?
        apply_param_limit(list_of_errors, "max_part_header_bytes", int32_override("AMBER_PARAMS_MAX_PART_HEADER_BYTES", v).to_i64) { |limit| config.max_part_header_bytes = limit.to_u32 }
      end
      if v = ENV["AMBER_PARAMS_MAX_WEBSOCKET_MESSAGE_BYTES"]?
        apply_param_limit(list_of_errors, "max_websocket_message_bytes", int32_override("AMBER_PARAMS_MAX_WEBSOCKET_MESSAGE_BYTES", v).to_i64) { |limit| config.max_websocket_message_bytes = limit.to_u32 }
      end
      if v = ENV["AMBER_PARAMS_MAX_DOCUMENT_BODY_BYTES"]?
        apply_param_limit(list_of_errors, "max_document_body_bytes", int32_override("AMBER_PARAMS_MAX_DOCUMENT_BODY_BYTES", v).to_i64) { |limit| config.max_document_body_bytes = limit.to_u32 }
      end
      if v = ENV["AMBER_PARAMS_MAX_MULTIPART_BODY_BYTES"]?
        apply_param_limit(list_of_errors, "max_multipart_body_bytes", int64_override("AMBER_PARAMS_MAX_MULTIPART_BODY_BYTES", v)) { |limit| config.max_multipart_body_bytes = limit.to_u64 }
      end
      if v = ENV["AMBER_PARAMS_MAX_MULTIPART_RESTORE_BYTES"]?
        apply_param_limit(list_of_errors, "max_multipart_restore_bytes", int64_override("AMBER_PARAMS_MAX_MULTIPART_RESTORE_BYTES", v)) { |limit| config.max_multipart_restore_bytes = limit.to_u64 }
      end
      if v = ENV["AMBER_PARAMS_MAX_FILE_BYTES"]?
        apply_param_limit(list_of_errors, "max_file_bytes", int64_override("AMBER_PARAMS_MAX_FILE_BYTES", v)) { |limit| config.max_file_bytes = limit.to_u32 }
      end
    end

    # Yields *written*, the number given for the limit *name*, when it is in
    # range, and adds its error to *list_of_errors* otherwise.
    private def self.apply_param_limit(list_of_errors : Array(String), name : String, written : Int64, & : Int64 ->) : Nil
      if error = ParamsConfig.range_error_for(name, written)
        list_of_errors << error
      else
        yield written
      end
    end

    SECURITY_HEADERS_PREFIX = "AMBER_SECURITY_HEADERS_"

    # The `AMBER_SECURITY_HEADERS_*` variables this module reads.
    LIST_OF_SECURITY_HEADERS_VARIABLES = %w(
      AMBER_SECURITY_HEADERS_CONTENT_TYPE_OPTIONS
      AMBER_SECURITY_HEADERS_FRAME_OPTIONS
      AMBER_SECURITY_HEADERS_CONTENT_SECURITY_POLICY
      AMBER_SECURITY_HEADERS_REFERRER_POLICY
      AMBER_SECURITY_HEADERS_PERMISSIONS_POLICY
      AMBER_SECURITY_HEADERS_CROSS_ORIGIN_OPENER_POLICY
      AMBER_SECURITY_HEADERS_STRICT_TRANSPORT_SECURITY
    )

    # Raises `Amber::Exceptions::ConfigurationError` for a variable under
    # `AMBER_SECURITY_HEADERS_` that names no setting, such as a misspelled
    # `AMBER_SECURITY_HEADERS_CONTENT_SECURITY_POLCY`: the header it meant
    # would keep its default without a word.
    def self.check_security_headers_variables! : Nil
      list_of_errors = [] of String
      ENV.keys.each do |variable_name|
        next unless variable_name.starts_with?(SECURITY_HEADERS_PREFIX)
        next if LIST_OF_SECURITY_HEADERS_VARIABLES.includes?(variable_name)

        message = "unknown environment variable #{variable_name}"
        if intended_name = Levenshtein.find(variable_name, LIST_OF_SECURITY_HEADERS_VARIABLES, tolerance: 3)
          message += "; did you mean #{intended_name}?"
        end
        list_of_errors << message
      end
      raise Amber::Exceptions::ConfigurationError.new(list_of_errors) unless list_of_errors.empty?
    end

    # An empty value is a valid override: it turns that header off.
    private def self.apply_security_headers(config : SecurityHeadersConfig) : Nil
      check_security_headers_variables!
      if v = ENV["AMBER_SECURITY_HEADERS_CONTENT_TYPE_OPTIONS"]?
        config.content_type_options = v
      end
      if v = ENV["AMBER_SECURITY_HEADERS_FRAME_OPTIONS"]?
        config.frame_options = v
      end
      if v = ENV["AMBER_SECURITY_HEADERS_CONTENT_SECURITY_POLICY"]?
        config.content_security_policy = v
      end
      if v = ENV["AMBER_SECURITY_HEADERS_REFERRER_POLICY"]?
        config.referrer_policy = v
      end
      if v = ENV["AMBER_SECURITY_HEADERS_PERMISSIONS_POLICY"]?
        config.permissions_policy = v
      end
      if v = ENV["AMBER_SECURITY_HEADERS_CROSS_ORIGIN_OPENER_POLICY"]?
        config.cross_origin_opener_policy = v
      end
      if v = ENV["AMBER_SECURITY_HEADERS_STRICT_TRANSPORT_SECURITY"]?
        config.strict_transport_security = v
      end
    end

    # :nodoc:
    # Gives *settings* from a flat (V1) file, or from no file, the secret in
    # `AMBER_SERVER_SECRET_KEY_BASE` when they have none of their own.
    def self.fill_secret_key_base(settings : Amber::Environment::Settings) : Nil
      return if settings.has_a_configured_secret_key_base?

      if v = ENV["AMBER_SERVER_SECRET_KEY_BASE"]?
        settings.secret_key_base = v
      end
    end

    # Returns *value*, the text of the numeric variable *variable_name*, as an
    # `Int32`. Raises `Amber::Exceptions::ConfigurationError` naming the
    # variable and quoting *value* when it is not a whole number in the
    # `Int32` range.
    private def self.int32_override(variable_name : String, value : String) : Int32
      whole_number_override(variable_name, value, Int32::MIN.to_i64, Int32::MAX.to_i64).to_i32
    end

    # Returns *value*, the text of the numeric variable *variable_name*, as an
    # `Int64`. Raises `Amber::Exceptions::ConfigurationError` naming the
    # variable and quoting *value* when it is not a whole number in the
    # `Int64` range.
    private def self.int64_override(variable_name : String, value : String) : Int64
      whole_number_override(variable_name, value, Int64::MIN, Int64::MAX)
    end

    # Returns *value* read as a decimal whole number from *smallest* to
    # *largest*. Raises `Amber::Exceptions::ConfigurationError` with
    # `whole_number_error` when it is not a whole number, is too large for an
    # `Int64`, or falls outside that range.
    #
    # *smallest* and *largest* are `Int64` because they bound settings of
    # every integer type, signed or not; each caller narrows the result.
    private def self.whole_number_override(variable_name : String, value : String, smallest : Int64, largest : Int64) : Int64
      number = written_whole_number(variable_name, value, smallest, largest)
      unless smallest <= number <= largest
        raise Amber::Exceptions::ConfigurationError.new(whole_number_error(variable_name, value, smallest, largest))
      end
      number
    end

    # Returns *value* read as a decimal whole number, before any range check:
    # the result may be negative or past *largest*, for a setting's own check
    # to name. Raises `Amber::Exceptions::ConfigurationError` with
    # `whole_number_error` when *value* is not a whole number or is too large
    # for an `Int64`; *smallest* and *largest* are the setting's range, which
    # the message states.
    private def self.written_whole_number(variable_name : String, value : String, smallest : Int64, largest : Int64) : Int64
      number = value.to_i64?
      unless number
        raise Amber::Exceptions::ConfigurationError.new(whole_number_error(variable_name, value, smallest, largest))
      end
      number
    end

    # Names *variable_name* and quotes *value* as written.
    private def self.whole_number_error(variable_name : String, value : String, smallest : Int64, largest : Int64) : String
      "#{variable_name} must be a whole number between #{smallest} and #{largest}, got #{value.inspect}"
    end

    # Returns *value*, the text of the numeric variable *variable_name*, as a
    # `Float64`. Raises `Amber::Exceptions::ConfigurationError` naming the
    # variable and quoting *value* when it is not a number or is not finite
    # (`inf`, `nan`, or a number past `Float64::MAX`).
    private def self.float_override(variable_name : String, value : String) : Float64
      number = value.to_f?
      unless number && number.finite?
        raise Amber::Exceptions::ConfigurationError.new(
          "#{variable_name} must be a finite number, got #{value.inspect}"
        )
      end
      number
    end

    # Parse a string value as a boolean.
    # Accepts "true", "1", "yes" (case-insensitive) as true; everything else is false.
    private def self.parse_bool(value : String) : Bool
      value.downcase.in?("true", "1", "yes")
    end

    # Returns the boolean in *variable_name*, in any letter case, or
    # *current_value* when the variable is unset or blank. Raises
    # `Amber::Exceptions::ConfigurationError` naming the variable for any text
    # that is neither true nor false.
    private def self.strict_bool_override(variable_name : String, current_value : Bool) : Bool
      value = ENV[variable_name]?
      return current_value if value.nil? || value.blank?

      case value.strip.downcase
      when "true", "1", "yes" then true
      when "false", "0", "no" then false
      else
        raise Amber::Exceptions::ConfigurationError.new(
          "#{variable_name} must be true, 1, yes, false, 0 or no, got #{value.inspect}"
        )
      end
    end
  end
end
