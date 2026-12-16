require "yaml"
require "./http2_config"
require "./interval_limit"
require "../server/request_slot_pool"

module Amber::Configuration
  # The `server.request_slots` settings: whether response buffers come from
  # a pool mapped once per server process, outside the collector's heap,
  # instead of one 32 KiB heap buffer per connection (`Amber::Server::RequestSlotPool`).
  #
  # Off by default for now. With it on, every response binds a slot only
  # while it is being written and returns it when it ends; a response that
  # finds the pool empty takes a heap buffer and is counted as a slot miss.
  #
  # ```yaml
  # server:
  #   request_slots:
  #     enabled: true
  #     count: 4096
  #     buffer_bytesize: 32768
  #     trim_interval_seconds: 10
  # ```
  class RequestSlotsConfig
    include YAML::Serializable

    MIN_BUFFER_BYTESIZE = Amber::Server::RequestSlotPool::MIN_BUFFER_BYTESIZE
    # The longest trim interval: `MAX_INTERVAL_SECONDS`, one day.
    MAX_TRIM_INTERVAL_SECONDS = MAX_INTERVAL_SECONDS
    MAX_BUFFER_BYTESIZE       = Amber::Server::RequestSlotPool::MAX_BUFFER_BYTESIZE

    # Whether responses take their buffers from the slot pool.
    @[YAML::Field(key: "enabled")]
    property? enabled : Bool = false

    # How many slots the pool maps. Unset, the server sizes it when it
    # starts: `server.max_connections` (after the open file limit) plus
    # 1,024 for HTTP/2 streams, at most 16,384; 2,048 with no connection
    # limit. From 1 to `Amber::Server::RequestSlotPool::MAX_COUNT`.
    @[YAML::Field(converter: Amber::Configuration::RequestSlotsConfig::CountConverter)]
    property count : UInt16? = nil

    # Reads `server.request_slots.count` from YAML as a whole number from 1
    # to `Amber::Server::RequestSlotPool::MAX_COUNT`, so a value outside that
    # is refused with the setting's own message instead of a YAML type
    # error. See decision 0056.
    module CountConverter
      # Reads *node* as an `Int64` (an integer, YAML digit separators, or an
      # alias of an `Int64`) and returns it through
      # `RequestSlotsConfig.count_within_range`, which raises
      # `Amber::Exceptions::ConfigurationError` outside the range. A
      # non-integer raises `YAML::ParseException`.
      def self.from_yaml(context : YAML::ParseContext, node : YAML::Nodes::Node) : UInt16
        RequestSlotsConfig.count_within_range(Int64.new(context, node))
      end

      # Writes *value* as a plain YAML integer.
      def self.to_yaml(value : UInt16, yaml : YAML::Nodes::Builder) : Nil
        value.to_yaml(yaml)
      end
    end

    # Returns *value* as a `server.request_slots.count`, or raises
    # `Amber::Exceptions::ConfigurationError` when it is below 1 or above
    # `Amber::Server::RequestSlotPool::MAX_COUNT`. The YAML converter and the
    # `AMBER_SERVER_REQUEST_SLOTS_COUNT` override read through it.
    def self.count_within_range(value : Int64) : UInt16
      unless value.in?(1_i64..Amber::Server::RequestSlotPool::MAX_COUNT.to_i64)
        raise Amber::Exceptions::ConfigurationError.new(
          "server.request_slots.count must be between 1 and #{Amber::Server::RequestSlotPool::MAX_COUNT}, got #{value}"
        )
      end
      value.to_u16
    end

    # Each slot's size in bytes, rounded up to whole pages. From
    # `MIN_BUFFER_BYTESIZE` to `MAX_BUFFER_BYTESIZE`.
    @[YAML::Field(converter: Amber::Configuration::RequestSlotsConfig::BufferBytesizeConverter)]
    property buffer_bytesize : UInt32 = Amber::Server::RequestSlotPool::DEFAULT_BUFFER_BYTESIZE

    # Reads `server.request_slots.buffer_bytesize` from YAML as a whole
    # number from `MIN_BUFFER_BYTESIZE` to `MAX_BUFFER_BYTESIZE`, so a value
    # outside that is refused with the setting's own message instead of a
    # YAML type error. See decision 0057.
    module BufferBytesizeConverter
      # Reads *node* as an `Int64` (an integer, YAML digit separators, or an
      # alias of an `Int64`) and returns it through
      # `RequestSlotsConfig.buffer_bytesize_within_range`, which raises
      # `Amber::Exceptions::ConfigurationError` outside the range. A
      # non-integer raises `YAML::ParseException`.
      def self.from_yaml(context : YAML::ParseContext, node : YAML::Nodes::Node) : UInt32
        RequestSlotsConfig.buffer_bytesize_within_range(Int64.new(context, node))
      end

      # Writes *value* as a plain YAML integer.
      def self.to_yaml(value : UInt32, yaml : YAML::Nodes::Builder) : Nil
        value.to_yaml(yaml)
      end
    end

    # Returns *value* as a `server.request_slots.buffer_bytesize`, or raises
    # `Amber::Exceptions::ConfigurationError` when it is below
    # `MIN_BUFFER_BYTESIZE` or above `MAX_BUFFER_BYTESIZE`. The YAML
    # converter, the `AMBER_SERVER_REQUEST_SLOTS_BUFFER_BYTESIZE` override
    # and `#validate!` read through it.
    def self.buffer_bytesize_within_range(value : Int64) : UInt32
      unless value.in?(MIN_BUFFER_BYTESIZE.to_i64..MAX_BUFFER_BYTESIZE.to_i64)
        raise Amber::Exceptions::ConfigurationError.new(
          "server.request_slots.buffer_bytesize must be between #{MIN_BUFFER_BYTESIZE} and #{MAX_BUFFER_BYTESIZE}, got #{value}"
        )
      end
      value.to_u32
    end

    # How often slots no request took since the previous trim hand their
    # pages back to the kernel.
    @[YAML::Field(converter: Amber::Configuration::HTTP2Config::SecondsConverter)]
    property trim_interval_seconds : Float64 = 10.0

    # Whether each slot is filled with a marker naming it when it returns,
    # so a stale-bytes bug shows up as that marker. For specs; it turns
    # trimming off.
    @[YAML::Field(key: "poison_on_release")]
    property? poison_on_release : Bool = false

    def initialize
    end

    def trim_interval : Time::Span
      @trim_interval_seconds.seconds
    end

    def validate! : Nil
      list_of_errors = [] of String
      if count = @count
        begin
          self.class.count_within_range(count.to_i64)
        rescue error : Amber::Exceptions::ConfigurationError
          list_of_errors << error.message.to_s
        end
      end
      begin
        self.class.buffer_bytesize_within_range(@buffer_bytesize.to_i64)
      rescue error : Amber::Exceptions::ConfigurationError
        list_of_errors << error.message.to_s
      end
      unless @trim_interval_seconds.finite? && @trim_interval_seconds > 0 && @trim_interval_seconds <= MAX_TRIM_INTERVAL_SECONDS
        list_of_errors << "server.request_slots.trim_interval_seconds must be a number above 0 and at most #{MAX_TRIM_INTERVAL_SECONDS.to_i} (one day), got #{@trim_interval_seconds}"
      end
      {% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
        if @enabled
          list_of_errors << "server.request_slots.enabled needs Crystal 1.22 or later; this build uses #{Crystal::VERSION}"
        end
      {% end %}
      raise Amber::Exceptions::ConfigurationError.new(list_of_errors) unless list_of_errors.empty?
    end
  end
end
