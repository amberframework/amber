require "http/server"
require "./parsers/*"
require "./file"

module Amber::Router
  module Types
    alias Key = String | Symbol
    alias Files = Hash(String, Amber::Router::File)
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

    def []?(key : Types::Key)
      _key = key.to_s
      route[_key]? || override_method?(_key) || json_value?(_key)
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
        uploaded_files.each_value do |uploaded_file|
          uploaded_file.delete_tempfile
        rescue ex : IO::Error
          Amber::Router::File::Log.warn(exception: ex) { "Could not delete the upload tempfile #{uploaded_file.path}; retrying later" }
          uploaded_file.defer_deletion
        end
        uploaded_files.clear
      end

      if body_copy = @body_copy
        @body_copy = nil
        Amber::Router::File.discard(body_copy)
      end
    end

    # Returns parsed URL-encoded form parameters, reusing the cached body parse.
    # Schema request parsing uses this after routing has inspected `_method`.
    def form_params : HTTP::Params
      form
    end

    # Whether the request body is URL-encoded form data.
    def url_encoded_form? : Bool
      !!content_type?(URL_ENCODED_FORM)
    end

    # Returns parsed multipart fields, reusing the cached body parse.
    def multipart_params : Types::Params
      multipart
    end

    # Returns all parsed multipart fields including repeated keys such as
    # `tags[]`, reusing the cached body parse.
    def multipart_form_params : HTTP::Params
      multipart
      @multipart_entries || HTTP::Params.new
    end

    def []=(key : Types::Key, value)
      query[key.to_s] = value
    end

    def has_key?(key : Types::Key) : Bool
      !!self.[key.to_s]?
    end

    # Returns every value sent for *key* across query, multipart, or form params.
    def fetch_all(key : Types::Key) : Array(String)
      _key = key.to_s
      if query.has_key?(_key)
        query.fetch_all(_key)
      elsif content_type?(MULTIPART_FORM)
        multipart_form_params.fetch_all(_key)
      else
        form.fetch_all(_key)
      end
    end

    # Decodes the entire application/json body as a `JSON::Serializable`
    # type, keeping arrays and nested objects intact (RFC 8259 sections 4
    # and 5). Uses the same bounded body as string field reads.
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

        decode_document(type, body)
      end
    end

    # The standard typed reader can finish at a comma. Only EOF completes
    # the request document, even after a valid first object.
    private def decode_document(type : T.class, body : String) : T forall T
      raise Amber::Exceptions::BadRequest.new("Invalid JSON request document.") unless body.valid_encoding?
      reader = ::JSON::PullParser.new(body)
      document = type.new(reader)
      raise Amber::Exceptions::BadRequest.new("Invalid JSON request document.") unless reader.kind.eof?
      document
    rescue error : ArgumentError
      raise error unless invalid_calendar_field?(type, body)
      raise Amber::Exceptions::BadRequest.new("Invalid JSON request document.")
    rescue ::JSON::ParseException | ::Time::Format::Error
      raise Amber::Exceptions::BadRequest.new("Invalid JSON request document.")
    end

    # A failed Time conversion raises the same exception class as arbitrary
    # application code. Confirm the failing field using the standard decoder
    # only on that exceptional path. Application converters own their errors.
    private def invalid_calendar_field?(type : T.class, body : String) : Bool forall T
      {% begin %}
        {% fields = T.instance_vars.select { |field| field.type == Time && !field.annotation(::JSON::Field) } %}
        {% unless fields.empty? %}
          reader = ::JSON::PullParser.new(body)
          reader.read_object do |key|
            case key
            when {{ fields.map(&.name.stringify).splat }}
              begin
                Time.new(reader)
              rescue ArgumentError | Time::Format::Error
                return true
              end
            else
              reader.skip
            end
          end
        {% end %}
      {% end %}
      false
    end

    def json(key : Types::Key)
      JSON.parse(self[key]?.to_s)
    rescue JSON::ParseException
      raise "Value of params.json(#{key.inspect}) is not JSON!"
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
    # collar: none, request_spec.cr covers absent multipart rejection and JSON body preservation before routing.
    def override_in_form_body?(key : String) : String?
      is_multipart = content_type?(MULTIPART_FORM)
      return unless is_multipart || url_encoded_form?
      if parsed = is_multipart ? @multipart : @form
        return parsed[key]?
      end

      limits = @request.param_budget.limits
      longest_copy = is_multipart ? Math.min(limits.max_multipart_restore_bytes, limits.max_multipart_body_bytes) : limits.max_form_body_bytes.to_i64
      body_length = @request.known_body_length
      return unless body_length && body_length <= longest_copy

      copy_streaming_body(is_multipart, body_length)
      # An absent body still reaches its parser. Retain the exact stream and
      # position together only when there is a seekable body to restore.
      checkpoint = @request.body.try do |stream|
        return unless HTTP::Request.rewindable_body?(stream)
        {stream, stream.pos}
      end
      begin
        is_multipart ? parse_multipart_in_place[key]? : parse_form_in_place[key]?
      rescue Amber::Exceptions::BadRequest | Amber::Schema::RequestParseError
        nil
      ensure
        if checkpoint
          stream, position = checkpoint
          stream.pos = position
        end
      end
    end

    def to_h : Types::Params
      params_hash = Types::Params.new
      query.each { |key, _| params_hash[key] = query[key] }
      form.each { |key, _| params_hash[key] = form[key] }

      route.each_key do |key|
        if value = route[key]
          params_hash[key] = value
        end
      end

      json.each_key { |key| params_hash[key] = json[key].to_s }
      multipart.each_key { |key| params_hash[key] = multipart[key].to_s }
      params_hash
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
    private def copy_streaming_body(is_multipart : Bool, body_length : Int64) : Nil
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
