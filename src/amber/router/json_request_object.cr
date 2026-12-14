require "json"

# Reads a request directly into string params. RFC 8259 section 9 permits
# Amber to limit nesting inside each field independently of its envelope.
class Amber::Router::JSONRequestObject
  include ::JSON::Serializable

  MAX_FIELD_DEPTH = 512_u16

  @[JSON::Field(ignore: true)]
  @params = Amber::Router::Types::Params.new

  # Reads one document, counting an array root as its first container.
  def self.read(body : String) : self
    pull = ::JSON::PullParser.new(body)
    if pull.kind.begin_object?
      pull.max_nesting = MAX_FIELD_DEPTH.to_i + 1
      document = new(pull)
    else
      pull.max_nesting = MAX_FIELD_DEPTH.to_i
      pull.skip
      document = new
    end
    pull.raise("Expected the end of the JSON body") unless pull.kind.eof?
    document.to_params["_json"] ||= body
    document
  end

  private def initialize
  end

  # Returns the document and its object members in the router's string format.
  def to_params : Amber::Router::Types::Params
    @params
  end

  # Crystal supplies source coordinates at its own integer width.
  # collar: none, JSON::Serializable dispatches this callback from .read. See the #on_unknown_json_attribute cases in json_request_object_spec.cr.
  protected def on_unknown_json_attribute(pull : ::JSON::PullParser, key : String, key_location : Tuple(T, T)) : Nil forall T
    @params[key] = if pull.kind.string?
                     pull.read_string
                   elsif pull.kind.begin_array? || pull.kind.begin_object?
                     ::JSON.build do |builder|
                       builder.max_nesting = MAX_FIELD_DEPTH.to_i
                       pull.read_raw(builder)
                     end
                   else
                     pull.read_raw
                   end
  end
end
