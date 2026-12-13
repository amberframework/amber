require "json"

# RFC 8259 section 9 permits an implementation-defined nesting limit.
# Field names belong to the application, so retain them through Unmapped
# until the router or schema applies its existing field contract.
class Amber::Router::JSONRequestObject
  include ::JSON::Serializable
  include ::JSON::Serializable::Unmapped

  private MAX_FIELD_DEPTH = 512_u16

  # Reads one document. Only a root object supplies the field envelope.
  def self.read(body : String) : ::JSON::Any
    pull = ::JSON::PullParser.new(body)
    if pull.kind.begin_object?
      pull.max_nesting = MAX_FIELD_DEPTH.to_i + 1
      document = ::JSON::Any.new(new(pull).json_unmapped)
    else
      pull.max_nesting = MAX_FIELD_DEPTH.to_i
      document = ::JSON::Any.new(pull)
    end
    pull.raise("Expected the end of the JSON body") unless pull.kind.eof?
    document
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
