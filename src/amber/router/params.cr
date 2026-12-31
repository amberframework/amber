require "http/server"
require "./parsers/*"
require "./file"
require "./uploaded_files"

module Amber::Router
  module Types
    alias Key = String | Symbol
    alias Files = Amber::Router::UploadedFiles
    alias Params = Hash(String, String)
  end

  class Params
    URL_ENCODED_FORM = "application/x-www-form-urlencoded"
    MULTIPART_FORM   = "multipart/form-data"
    APPLICATION_JSON = "application/json"

    @files : Types::Files?
    @multipart : Types::Params?
    @multipart_entries : HTTP::Params?
    @json : Types::Params?
    @form : HTTP::Params?
    # The tempfile copy of a multipart body that `request.body` was rewound
    # to after parsing; see `Parsers::Multipart.parse`.
    @body_copy : ::File?

    def initialize(@request : HTTP::Request)
    end

    def [](key : Types::Key) : String
      self.[key]? || raise Amber::Exceptions::Validator::InvalidParam.new(key)
    end

    # Returns the value for *key*: the current route match's, otherwise the one
    # in the query, the form or multipart fields, or the JSON body. Returns `nil`
    # when none of them has it.
    def []?(key : Types::Key) : String?
      _key = key.to_s
      @request.matched_route[_key]? || override_method?(_key) || json_value?(_key)
    end

    def files
      multipart unless @multipart
      @files ||= Types::Files.new
    end

    # Deletes the tempfiles behind `files` and the multipart body copy, if
    # the body was parsed, then empties `files`. It reads only what was
    # already parsed, so it never parses a body itself. A file that cannot
    # be deleted is logged and kept for
    # `Amber::Router::File.retry_leftover_deletions`, so the rest are still
    # removed and the request's own error, if any, is kept.
    def delete_uploaded_files : Nil
      if uploaded_files = @files
        uploaded_files.release_files do |uploaded_file|
          uploaded_file.delete_tempfile
        rescue ex : IO::Error
          Amber::Router::File::Log.warn(exception: ex) { "Could not delete the upload tempfile #{uploaded_file.path}; retrying later" }
          uploaded_file.defer_deletion
        end
      end

      if body_copy = @body_copy
        @body_copy = nil
        Amber::Router::File.discard(body_copy)
      end
    end

    # Returns a copy of the parsed URL-encoded form fields, reusing the
    # cached body parse. Schema request parsing uses this after routing has
    # inspected `_method`. Like `#multipart_form_params`, a change to the
    # copy leaves `#[]` and `#fetch_all` on what the client sent.
    def form_params : HTTP::Params
      form.clone
    end

    # Whether the request body is URL-encoded form data.
    def url_encoded_form? : Bool
      !!content_type?(URL_ENCODED_FORM)
    end

    # Returns a copy of the parsed multipart fields, reusing the cached body
    # parse. A change to the copy reaches neither `#[]` nor `#fetch_all`, so
    # for a multipart field both answer what the client sent.
    def multipart_params : Types::Params
      multipart.dup
    end

    # Returns a copy of every parsed multipart field, including repeated
    # keys such as `tags[]`, reusing the cached body parse. Like
    # `#multipart_params`, a change to the copy leaves `#[]` and
    # `#fetch_all` unchanged.
    def multipart_form_params : HTTP::Params
      multipart_entries.clone
    end

    def []=(key : Types::Key, value)
      query[key.to_s] = value
    end

    def has_key?(key : Types::Key) : Bool
      !!self.[key.to_s]?
    end

    # Returns every value sent for *key*. A route parameter comes first and
    # alone, as `#[]` reads it first; otherwise the query values, else the
    # multipart or URL-encoded form values. A JSON body is not read.
    def fetch_all(key : Types::Key) : Array(String)
      _key = key.to_s
      if route_value = @request.matched_route[_key]?
        [route_value]
      elsif query.has_key?(_key)
        query.fetch_all(_key)
      elsif content_type?(MULTIPART_FORM)
        multipart_entries.fetch_all(_key)
      else
        form.fetch_all(_key)
      end
    end

    # Decodes the entire application/json body as a `JSON::Serializable`
    # type, keeping arrays and nested objects intact (RFC 8259 sections 4
    # and 5). Uses the same bounded body and nesting limit
    # (`JSONRequestObject.pull_parser`) as string field reads.
    # A rejected document raises BadRequest again on subsequent body and
    # JSON field reads, including reads of previously cached fields.
    #
    # ```
    # document = request.params.json_as(OrderDocument)
    # ```
    def json_as(type : T.class) : T forall T
      {% unless T <= ::JSON::Serializable %}
        {% raise "The document type must include JSON::Serializable" %}
      {% end %}
      unless content_type?(APPLICATION_JSON)
        raise Amber::Exceptions::BadRequest.new("Expected an application/json request body.")
      end

      @request.guard_body_read do
        body = @request.read_document_body
        raise Amber::Exceptions::BadRequest.new("The JSON request body is empty.") if body.empty?

        self.class.decode_document(type, body, "Invalid JSON request document.")
      end
    end

    # :nodoc:
    # Decodes *body*, one JSON document, into *type* for `#json_as` and
    # `.parse_json_value`, raising `Amber::Exceptions::BadRequest` with
    # *refusal* for invalid UTF-8, malformed or wrong-shaped JSON, a `Time` or
    # `UUID` value that does not convert, or content after the document. The
    # standard typed reader can finish at a comma; only EOF completes the
    # document, even after a valid first object.
    def self.decode_document(type : T.class, body : String, refusal : String) : T forall T
      raise Amber::Exceptions::BadRequest.new(refusal) unless body.valid_encoding?
      reader = JSONRequestObject.pull_parser(body)
      begin
        document = type.new(reader)
      rescue error : ArgumentError | ::Time::Format::Error
        raise error unless failed_standard_conversion?(type, body, reader)
        raise Amber::Exceptions::BadRequest.new(refusal)
      end
      raise Amber::Exceptions::BadRequest.new(refusal) unless reader.kind.eof?
      document
    rescue error : ::JSON::ParseException
      # Only a JSON::Serializable type runs application callbacks; every
      # other reader's ParseException (NamedTuple, Hash, Array, scalars)
      # is the client's input.
      {% if T <= ::JSON::Serializable %}
        if reader && reader.kind.eof? && callback_parse_failure?(type, body, error)
          raise error
        end
      {% end %}
      raise Amber::Exceptions::BadRequest.new(refusal)
    end

    # The standard decoder reports a missing attribute after the closing
    # brace. A callback can also fail here while reading a separate input.
    # Preserve the latter only after verifying the complete wire object.
    # collar: none, decode_document calls it; request_spec.cr "#json_as" covers the callback re-raise and params_spec.cr "#json" the refusals
    private def self.callback_parse_failure?(type : T.class, body : String, error : ::JSON::ParseException) : Bool forall T
      return false if error.is_a?(::JSON::SerializableError) && error.klass == type.to_s
      replay = JSONRequestObject.pull_parser(body)
      return false unless replay.kind.begin_object?
      replay.skip
      replay.kind.eof?
    rescue ::JSON::ParseException
      false
    end

    # Time.new and UUID.new consume the string before checking its value.
    # Replay only these standard conversions and match the position
    # immediately after that string. A callback that stopped earlier owns its
    # original exception.
    private def self.failed_standard_conversion?(type : T.class, body : String, failed_reader : ::JSON::PullParser) : Bool forall T
      replay = JSONRequestObject.pull_parser(body)
      invalid_standard_field?(type, replay) && replay.location == failed_reader.location
    rescue ::JSON::ParseException
      # The callback stopped before the malformed remainder was read.
      false
    end

    # Each successful step consumes one value. On failure, leave the reader
    # at the same token as the typed decoder, including inside arrays and dictionaries.
    private def self.invalid_standard_field?(type : T.class, reader : ::JSON::PullParser) : Bool forall T
      {% if T == ::Time %}
        if reader.kind.string?
          begin
            ::Time.new(reader)
          rescue ArgumentError | ::Time::Format::Error
            return true
          end
          return false
        end
      {% elsif T == ::UUID %}
        if reader.kind.string?
          begin
            ::UUID.new(reader)
          rescue ArgumentError
            return true
          end
          return false
        end
      {% elsif T < Array %}
        if reader.kind.begin_array?
          element_type = typeof(type.new(reader).first || raise ArgumentError.new)
          reader.read_array do
            return true if invalid_standard_field?(element_type, reader)
          end
          return false
        end
      {% elsif T < ::Tuple %}
        if reader.kind.begin_array?
          reader.read_begin_array
          {% for index in 0...T.type_vars.size %}
            return true if invalid_standard_field?(type[{{ index }}], reader)
          {% end %}
          reader.read_end_array
          return false
        end
      {% elsif T < ::Hash %}
        if reader.kind.begin_object?
          value_type = typeof(type.new(reader).first_value || raise ArgumentError.new)
          reader.read_object do
            return true if invalid_standard_field?(value_type, reader)
          end
          return false
        end
      {% elsif T < ::JSON::Serializable %}
        if reader.kind.begin_object?
          reader.read_object do |key|
            {% for field in T.instance_vars %}
              {% settings = field.annotation(::JSON::Field) %}
              {% unless settings && (settings[:ignore] || settings[:ignore_deserialize] || settings[:converter]) %}
                {% wire_key = (settings && settings[:key]) || field.name.stringify %}
                {% for item_type in field.type.union_types %}
                  {% if item_type == Time || item_type == ::UUID || item_type < Array || item_type < ::Tuple || item_type < ::Hash || item_type < ::JSON::Serializable %}
                    if key == {{ wire_key }}
                      # Resolve file-private types through their owner without
                      # constructing the object or running application code.
                      nested_type = typeof(type.new(reader).@{{ field.name }} || raise ArgumentError.new)
                      {% root = settings && settings[:root] %}
                      {% if root %}
                        {% roots = root.is_a?(ArrayLiteral) || root.is_a?(TupleLiteral) ? root : [root] %}
                        {% for wire_name in roots %}
                          reader.on_key!({{ wire_name }}) do
                        {% end %}
                      {% end %}
                      return true if invalid_standard_field?(nested_type, reader)
                      {% if root %}
                        {% for wire_name in roots %}
                          end
                        {% end %}
                      {% end %}
                      next
                    end
                  {% end %}
                {% end %}
              {% end %}
            {% end %}
            reader.skip
          end
          return false
        end
      {% end %}
      reader.skip
      false
    end

    # Parses the value of *key*, a JSON document sent in one parameter (a
    # form field, a query parameter, or a field of a JSON body), into
    # *type*, usually a `JSON::Serializable` struct.
    #
    # Raises `Amber::Exceptions::BadRequest` (answered with 400) when the
    # parameter is missing or empty, is not valid UTF-8, is not one JSON
    # document (malformed, or followed by more content), nests deeper than
    # a JSON request body may, lacks a field *type* requires, carries one of
    # the wrong type, or holds a `Time` or `UUID` value that does not
    # convert. It decodes as `#json_as` does.
    #
    # ```
    # struct Address
    #   include JSON::Serializable
    #   getter city : String
    # end
    #
    # params.json("address", Address).city # => "New York"
    # ```
    def json(key : Types::Key, type : T.class) : T forall T
      self.class.parse_json_value(key, self[key]?, type)
    end

    # Parses *value*, the text of parameter *key*, into *type*, as `#json`
    # describes; `Amber::Controller::SchemaParamsWrapper#json` shares it.
    def self.parse_json_value(key : Types::Key, value : String?, type : T.class) : T forall T
      if value.nil? || value.empty?
        raise Amber::Exceptions::BadRequest.new("Parameter #{key.to_s.inspect} has no JSON value")
      end
      decode_document(type, value, "Parameter #{key.to_s.inspect} is not JSON of the expected shape")
    end

    def override_method?(key : Types::Key)
      _key = key.to_s
      query[_key]? || form_value?(_key) || multipart_value?(_key)
    end

    # :nodoc:
    # Returns the form body's *key* field for `HTTP::Request#method` and
    # leaves `request.body` as readable as it was: the same rewindable body
    # at the same position, or a rewindable copy of a body that streams.
    #
    # Returns nil, reading nothing, when the body's length is unknown or past
    # what Amber copies. Also returns nil for a body the parse rejects; the
    # request remembers the rejection, and routing and `params` raise it.
    # collar: none, HTTP::Request#method calls this internal entry point across types. See the #override_in_form_body? cases in request_budget_spec.cr; request_spec.cr checks JSON preservation and refusal.
    def override_in_form_body?(key : String) : String?
      is_multipart = content_type?(MULTIPART_FORM)
      return unless is_multipart || url_encoded_form?
      if parsed = is_multipart ? @multipart : @form
        return parsed[key]?
      end

      limits = @request.param_budget.limits
      longest_copy = is_multipart ? Math.min(limits.max_multipart_restore_bytes, limits.max_multipart_body_bytes) : limits.max_form_body_bytes.to_u64
      body_length = @request.known_body_length
      return unless body_length && body_length <= longest_copy

      copy_streaming_body(is_multipart, body_length)
      read_form_key_in_place(key, is_multipart)
    end

    # Keep a cached multipart read and the next request reader at the same position.
    # collar: none, The internal #override_in_form_body? entry exercises this helper. See its budget and rewind cases in request_budget_spec.cr.
    private def read_form_key_in_place(key : String, is_multipart : Bool) : String?
      body = @request.body
      body_start = body.try do |stream|
        # Longer than it declared: the copy and the rest stay unread.
        return unless HTTP::Request.rewindable_body?(stream)
        stream.pos
      end
      begin
        is_multipart ? parse_multipart_in_place[key]? : parse_form_in_place[key]?
      rescue Amber::Exceptions::BadRequest | Amber::Schema::RequestParseError
        nil
      ensure
        body.try(&.pos=(body_start)) if body_start
      end
    end

    # The one rule for a name that arrives from several places: the value the
    # matched route holds for it stands, whatever the query string or the body
    # sent under that name. It writes into *sent*, so a caller passes a hash it
    # built itself. The block turns a route value into the hash's value type.
    # :nodoc:
    def self.put_route_values_over(sent : Hash(String, T), route_values : Hash(String, String), & : String -> T) : Hash(String, T) forall T
      route_values.each { |name, value| sent[name] = yield value }
      sent
    end

    # Every value of the request by name. When the query and the body carry the
    # same name, the body's value stands; the matched route's stands over both.
    def to_h : Types::Params
      params_hash = Types::Params.new
      query.each { |key, _| params_hash[key] = query[key] }
      form.each { |key, _| params_hash[key] = form[key] }
      json.each_key { |key| params_hash[key] = json[key].to_s }
      multipart.each_key { |key| params_hash[key] = multipart[key].to_s }
      self.class.put_route_values_over(params_hash, route, &.itself)
    end

    private def query
      @request.query_params
    end

    private def form : HTTP::Params
      return HTTP::Params.parse("") unless content_type?(URL_ENCODED_FORM)
      @request.raise_body_rejection!
      if parsed = @form
        return parsed
      end
      @form = parse_body { Parsers::FormData.parse(@request) }
    end

    # Replaces a body that cannot be rewound with a copy that can: a form in
    # memory, a multipart body in a tempfile. *body_length* is its declared
    # length; the copy's buffer grows with the bytes that arrive.
    private def copy_streaming_body(is_multipart : Bool, body_length : UInt64) : Nil
      body = @request.body
      return if body.nil? || HTTP::Request.rewindable_body?(body)

      # An empty body needs no tempfile.
      if is_multipart && body_length > 0
        @body_copy = Parsers::Multipart.copy_body_for_restore(@request, @request.param_budget.limits)
      else
        @request.body = Parsers::FormData.copy_body(body, body_length)
      end
    end

    private def parse_form_in_place : HTTP::Params
      body = @request.body
      @form = parse_body do
        body ? Parsers::FormData.parse_stream(@request, body, @request.param_budget) : HTTP::Params.new
      end
    end

    private def parse_multipart_in_place : Types::Params
      fields, entries, @files = parse_body { Parsers::Multipart.parse_parts_with_entries(@request, @request.param_budget) }
      @multipart_entries = entries
      @multipart = fields
    end

    private def form_value?(key : String) : String?
      return unless content_type?(URL_ENCODED_FORM)
      form[key]?
    end

    private def multipart : Types::Params
      @request.raise_body_rejection!
      if parsed = @multipart
        return parsed
      end
      return Types::Params.new unless content_type?(MULTIPART_FORM)

      earlier_copy = @body_copy
      fields, entries, @files, @body_copy = parse_body { Parsers::Multipart.parse_with_entries(@request) }
      Amber::Router::File.discard(earlier_copy) if earlier_copy
      @multipart_entries = entries
      @multipart = fields
    end

    private def multipart_entries : HTTP::Params
      multipart
      @multipart_entries || HTTP::Params.new
    end

    private def multipart_value?(key : String) : String?
      return unless content_type?(MULTIPART_FORM)
      multipart[key]?
    end

    private def json : Types::Params
      return Types::Params.new unless content_type?(APPLICATION_JSON)
      @request.raise_body_rejection!
      if parsed = @json
        return parsed
      end
      @json = parse_body { Parsers::JSON.parse(@request) }
    end

    # Parses the body through `HTTP::Request#guard_body_read`, so a rejected
    # body is rejected again on every later read.
    private def parse_body(& : -> T) : T forall T
      @request.guard_body_read { yield }
    end

    private def json_value?(key : String) : String?
      return unless content_type?(APPLICATION_JSON)
      json[key]?
    end

    private def route
      @request.matched_route.params
    end

    # Whether *content_type*'s media type, the part before any `;`
    # parameters, is *expected*, compared without regard to letter case.
    # `Application/X-WWW-Form-Urlencoded; charset=utf-8` is a URL-encoded
    # form; `application/x-www-form-urlencodedx` is not.
    def self.media_type?(content_type : String?, expected : String) : Bool
      return false unless content_type
      media_type_end = content_type.byte_index(';') || content_type.bytesize
      media_type = content_type.byte_slice(0, media_type_end).strip
      media_type.compare(expected, case_insensitive: true) == 0
    end

    private def content_type?(header_type : String) : Bool
      content_type = @request.headers["Content-Type"]?
      self.class.media_type?(content_type, header_type)
    end
  end
end
