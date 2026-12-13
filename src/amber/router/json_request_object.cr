require "json"

# Converts a JSON request into router params or schema fields.
# RFC 8259 section 9 permits a limit on each application's field.
class Amber::Router::JSONRequestObject
  # Application-defined keys exist only at the schema conversion boundary.
  private class Envelope
    include ::JSON::Serializable
    include ::JSON::Serializable::Unmapped
  end

  private MAX_FIELD_DEPTH = 512_u16

  private def initialize(@body : String, @fields : Hash(String, ::JSON::Any), @object_root : Bool)
  end

  # Reads exactly one document. Only an object supplies a field envelope.
  def self.read(body : String) : self
    pull = ::JSON::PullParser.new(body)
    object_root = pull.kind.begin_object?
    if object_root
      pull.max_nesting = MAX_FIELD_DEPTH.to_i + 1
      fields = Envelope.new(pull).json_unmapped
    else
      pull.max_nesting = MAX_FIELD_DEPTH.to_i
      key = pull.kind.begin_array? ? "data" : "value"
      fields = {key => ::JSON::Any.new(pull)}
    end
    pull.raise("Expected the end of the JSON body") unless pull.kind.eof?
    new(body, fields, object_root)
  end

  # Returns the request fields in the schema parser's existing representation.
  def schema_fields : Hash(String, ::JSON::Any)
    @fields
  end

  # Keeps the original document and exposes only object members as params.
  def to_params : Amber::Router::Types::Params
    params = Amber::Router::Types::Params.new
    return params if @body == "{}" || @body == "[]"
    params["_json"] = @body
    if @object_root
      @fields.each { |key, field| params[key] = JSONRequestObject.param_value(field) }
    end
    params
  end

  # Converts a field to the params string representation. Crystal's default
  # JSON builder accepts fewer nested containers than its reader.
  def self.param_value(value : ::JSON::Any) : String
    if text = value.as_s?
      return text
    end
    ::JSON.build do |builder|
      builder.max_nesting = MAX_FIELD_DEPTH.to_i
      value.to_json(builder)
    end
  end
end
