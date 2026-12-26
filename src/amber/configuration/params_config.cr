require "yaml"

module Amber::Configuration
  # Bounds on the request parameters Amber parses from query strings,
  # URL-encoded bodies, and multipart fields.
  #
  # Every limit has a safe default, so an application that never mentions
  # this section is protected. A request that exceeds a limit is answered
  # with `400 Bad Request` and never allocates in proportion to a number
  # written inside the request.
  #
  # ```yaml
  # # config/environments/production.yml
  # params:
  #   max_array_index: 250
  #   max_params: 2000
  # ```
  #
  # Each value can also be set with an `AMBER_PARAMS_<KEY>` environment
  # variable, for example `AMBER_PARAMS_MAX_ARRAY_INDEX=250`.
  class ParamsConfig
    include YAML::Serializable

    # The largest index accepted in a bracket key such as `items[100]`.
    @[YAML::Field(converter: Amber::Configuration::ParamsConfig::LimitConverter(UInt32))]
    property max_array_index : UInt32 = 100_u32

    # How far past the current end of an array an index may point. An
    # index farther ahead than this is rejected instead of padding the
    # array with empty entries.
    @[YAML::Field(converter: Amber::Configuration::ParamsConfig::LimitConverter(UInt32))]
    property max_array_index_gap : UInt32 = 32_u32

    # The total number of empty entries one request may create while filling
    # gaps between array indices.
    @[YAML::Field(converter: Amber::Configuration::ParamsConfig::LimitConverter(UInt32))]
    property max_array_padding : UInt32 = 1_000_u32

    # The number of parameters (fields and uploads) one request may carry.
    @[YAML::Field(converter: Amber::Configuration::ParamsConfig::LimitConverter(UInt32))]
    property max_params : UInt32 = 1_000_u32

    # The number of segments in one key: `a[b][c]` has three.
    @[YAML::Field(converter: Amber::Configuration::ParamsConfig::LimitConverter(UInt16))]
    property max_nesting_depth : UInt16 = 32_u16

    # The length of one parameter name, in bytes.
    @[YAML::Field(converter: Amber::Configuration::ParamsConfig::LimitConverter(UInt32))]
    property max_key_bytes : UInt32 = 1_024_u32

    # The length of one parameter value, in bytes. Uploaded files are not
    # counted here.
    @[YAML::Field(converter: Amber::Configuration::ParamsConfig::LimitConverter(UInt32))]
    property max_value_bytes : UInt32 = 1_048_576_u32

    # The size of a complete `application/x-www-form-urlencoded` body, in bytes.
    @[YAML::Field(converter: Amber::Configuration::ParamsConfig::LimitConverter(UInt32))]
    property max_form_body_bytes : UInt32 = 8_388_608_u32

    # The size of a complete `multipart/form-data` body, in bytes, counted
    # while it streams.
    @[YAML::Field(converter: Amber::Configuration::ParamsConfig::LimitConverter(UInt64))]
    property max_multipart_body_bytes : UInt64 = 134_217_728_u64

    # The largest multipart body, in bytes, that Amber copies to a tempfile
    # so `request.body` can be read again after the form is parsed. Amber
    # parses the body before the action runs (the CSRF pipe reads `_csrf`
    # from `params`), which drains it; the copy hands the action the bytes
    # the client sent. A body is copied only when its declared
    # `Content-Length` is within this limit and `max_multipart_body_bytes`;
    # a larger body, or one without `Content-Length`, stays drained. `0`
    # turns the copy off.
    #
    # `HTTP::Request#method` looks for a `_method` field only in a multipart
    # body it can put back, so this is also the longest multipart form whose
    # `_method` field chooses the route. A longer form names its method in
    # the query string (`action="/photos/1?_method=PATCH"`).
    @[YAML::Field(converter: Amber::Configuration::ParamsConfig::LimitConverter(UInt64))]
    property max_multipart_restore_bytes : UInt64 = 8_388_608_u64

    # The size of one uploaded file, in bytes, counted while it streams.
    # Schema contracts hold uploads in memory, so the accepted range stops
    # at 1 GiB.
    @[YAML::Field(converter: Amber::Configuration::ParamsConfig::LimitConverter(UInt32))]
    property max_file_bytes : UInt32 = 67_108_864_u32

    # The size of one multipart part's boundary line and headers, in bytes.
    @[YAML::Field(converter: Amber::Configuration::ParamsConfig::LimitConverter(UInt32))]
    property max_part_header_bytes : UInt32 = 16_384_u32

    # The size of a JSON, CBOR, COSE or application-parsed document body that Amber
    # reads for schema validation or `params`, in bytes.
    @[YAML::Field(converter: Amber::Configuration::ParamsConfig::LimitConverter(UInt32))]
    property max_document_body_bytes : UInt32 = 8_388_608_u32

    # The size of one incoming WebSocket message, in bytes, counted across
    # its frames and fragments as they arrive.
    @[YAML::Field(converter: Amber::Configuration::ParamsConfig::LimitConverter(UInt32))]
    property max_websocket_message_bytes : UInt32 = 2_097_152_u32

    # Whether a request may carry a compressed body: one whose
    # `Content-Encoding` names a coding other than `identity` (for example
    # `gzip`), or one that `HTTP::Server` already wrapped in a decompressing
    # reader, as Crystal before 1.21.1 does. Off by default: such a request is
    # answered with `415 Unsupported Media Type` before routing or any pipe
    # reads its body, so a small compressed body cannot inflate into a large
    # one. An application that accepts compressed uploads turns it on and
    # bounds the body itself; on Crystal before 1.21.1 the body then arrives as
    # a reader that inflates without limit.
    #
    # ```yaml
    # params:
    #   accepts_encoded_request_bodies: true
    # ```
    #
    # `AMBER_PARAMS_ACCEPTS_ENCODED_REQUEST_BODIES=true` turns it on too.
    property? accepts_encoded_request_bodies : Bool = false

    # The accepted range of each limit, in the order a refusal lists them. The
    # ranges keep every limit far from integer overflow and reject settings
    # that would disable a limit. Each limit's own type is the smallest
    # unsigned one that holds its range.
    RANGES = {
      "max_array_index"             => 0_u64..1_000_000_u64,
      "max_array_index_gap"         => 0_u64..1_000_000_u64,
      "max_array_padding"           => 0_u64..10_000_000_u64,
      "max_params"                  => 1_u64..1_000_000_u64,
      "max_nesting_depth"           => 1_u64..1_024_u64,
      "max_key_bytes"               => 1_u64..1_048_576_u64,
      "max_value_bytes"             => 1_u64..268_435_456_u64,
      "max_form_body_bytes"         => 1_u64..1_073_741_824_u64,
      "max_part_header_bytes"       => 1_u64..1_048_576_u64,
      "max_websocket_message_bytes" => 125_u64..1_073_741_824_u64,
      "max_document_body_bytes"     => 1_u64..1_073_741_824_u64,
      "max_multipart_body_bytes"    => 1_u64..68_719_476_736_u64,
      "max_multipart_restore_bytes" => 0_u64..68_719_476_736_u64,
      "max_file_bytes"              => 1_u64..1_073_741_824_u64,
    }

    # Reads one limit from YAML: a whole number, or an alias of one, whatever
    # the type of the setting that holds the anchor. `ParamsConfig.new` has
    # refused a number outside `RANGES` before this runs. Anything else than a
    # whole number raises `YAML::ParseException`.
    #
    # YAML matches an alias with its anchor by type. An anchor written here is
    # recorded as `Int32`, or as `Int64` for a `UInt64` limit, so a signed
    # setting of another section can share the number.
    module LimitConverter(T)
      # Returns the number written in *node* as the limit's own type.
      def self.from_yaml(context : YAML::ParseContext, node : YAML::Nodes::Node) : T
        number = Int64.new(YAML::ParseContext.new, ParamsConfig.unaliased(node))
        if node.is_a?(YAML::Nodes::Scalar)
          context.record_anchor(node, {{ T == UInt64 ? "number".id : "number.to_i32".id }})
        end
        T.new(number)
      end

      # Writes *value* as a plain YAML integer.
      def self.to_yaml(value : T, yaml : YAML::Nodes::Builder) : Nil
        value.to_yaml(yaml)
      end
    end

    # Reads the `params` section. A limit outside its range in `RANGES`, such
    # as a negative one, raises `Amber::Exceptions::ConfigurationError` that
    # lists every refused limit of the section.
    def self.new(ctx : YAML::ParseContext, node : YAML::Nodes::Node) : self
      refuse_limits!(written_range_errors(node)) if node.is_a?(YAML::Nodes::Mapping)
      previous_def
    end

    # Returns why *value* is refused for the limit *name*, a key of `RANGES`,
    # or nil when it is in range. *value* is signed when it was read from text.
    def self.range_error_for(name : String, value : Int64 | UInt64) : String?
      range = RANGES[name]
      return if range.includes?(value)
      "params.#{name} must be between #{range.begin} and #{range.end}, got #{value}"
    end

    # Raises `Amber::Exceptions::ConfigurationError` listing
    # *list_of_errors*, and nothing when it is empty.
    def self.refuse_limits!(list_of_errors : Array(String)) : Nil
      raise Amber::Exceptions::ConfigurationError.new(list_of_errors) unless list_of_errors.empty?
    end

    # :nodoc:
    # The node *node* stands for when it is an alias, else *node* itself.
    def self.unaliased(node : YAML::Nodes::Node) : YAML::Nodes::Node
      node.is_a?(YAML::Nodes::Alias) ? (node.value || node) : node
    end

    # The error of each limit *mapping* sets out of range, in the order of
    # `RANGES`. A value that is no whole number is left for `LimitConverter`.
    private def self.written_range_errors(mapping : YAML::Nodes::Mapping) : Array(String)
      errors_by_name = {} of String => String
      YAML::Schema::Core.each(mapping) do |key_node, value_node|
        next unless key_node.is_a?(YAML::Nodes::Scalar) && RANGES.has_key?(key_node.value)
        scalar = unaliased(value_node)
        next unless scalar.is_a?(YAML::Nodes::Scalar) && (written = whole_number?(scalar))
        if error = range_error_for(key_node.value, written)
          errors_by_name[key_node.value] = error
        end
      end
      RANGES.keys.compact_map { |name| errors_by_name[name]? }
    end

    private def self.whole_number?(scalar : YAML::Nodes::Scalar) : Int64?
      Int64.new(YAML::ParseContext.new, scalar)
    rescue YAML::ParseException
      nil
    end

    def initialize
    end

    # Raises `Amber::Exceptions::ConfigurationError` listing every limit
    # outside its range in `RANGES`.
    def validate! : Nil
      limits = {
        "max_array_index"             => @max_array_index.to_u64,
        "max_array_index_gap"         => @max_array_index_gap.to_u64,
        "max_array_padding"           => @max_array_padding.to_u64,
        "max_params"                  => @max_params.to_u64,
        "max_nesting_depth"           => @max_nesting_depth.to_u64,
        "max_key_bytes"               => @max_key_bytes.to_u64,
        "max_value_bytes"             => @max_value_bytes.to_u64,
        "max_form_body_bytes"         => @max_form_body_bytes.to_u64,
        "max_part_header_bytes"       => @max_part_header_bytes.to_u64,
        "max_websocket_message_bytes" => @max_websocket_message_bytes.to_u64,
        "max_document_body_bytes"     => @max_document_body_bytes.to_u64,
        "max_multipart_body_bytes"    => @max_multipart_body_bytes.to_u64,
        "max_multipart_restore_bytes" => @max_multipart_restore_bytes.to_u64,
        "max_file_bytes"              => @max_file_bytes.to_u64,
      }
      self.class.refuse_limits!(limits.compact_map { |name, value| self.class.range_error_for(name, value) })
    end
  end
end
