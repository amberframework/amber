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

    MIN_BUFFER_BYTESIZE = 4_096
    # The longest trim interval: `MAX_INTERVAL_SECONDS`, one day.
    MAX_TRIM_INTERVAL_SECONDS = MAX_INTERVAL_SECONDS
    MAX_BUFFER_BYTESIZE       = 1_048_576

    # Whether responses take their buffers from the slot pool.
    @[YAML::Field(key: "enabled")]
    property? enabled : Bool = false

    # How many slots the pool maps. Unset, the server sizes it when it
    # starts: `server.max_connections` (after the open file limit) plus
    # 1,024 for HTTP/2 streams, at most 16,384; 2,048 with no connection
    # limit.
    property count : Int32? = nil

    # Each slot's size in bytes, rounded up to whole pages.
    property buffer_bytesize : Int32 = 32_768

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
      if (count = @count) && !count.in?(1..Amber::Server::RequestSlotPool::MAX_COUNT)
        list_of_errors << "server.request_slots.count must be between 1 and #{Amber::Server::RequestSlotPool::MAX_COUNT}, got #{count}"
      end
      unless @buffer_bytesize.in?(MIN_BUFFER_BYTESIZE..MAX_BUFFER_BYTESIZE)
        list_of_errors << "server.request_slots.buffer_bytesize must be between #{MIN_BUFFER_BYTESIZE} and #{MAX_BUFFER_BYTESIZE}, got #{@buffer_bytesize}"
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
