require "json"

# Reads a request directly into string params. RFC 8259 section 9 permits
# Amber to limit nesting inside each field independently of its envelope.
class Amber::Router::JSONRequestObject
  include ::JSON::Serializable

  MAX_FIELD_DEPTH = 512_u16

  @[JSON::Field(ignore: true)]
  @params = Amber::Router::Types::Params.new

  # Reads one JSON document into params. `_json` holds the whole body. When
  # the root is an object, each member is also stored under its key (see
  # `#on_unknown_json_attribute`); any other root gives only `_json`. An array
  # root counts as the first of its `MAX_FIELD_DEPTH` containers; the object
  # envelope does not count. Raises `JSON::ParseException` past that depth,
  # on incomplete input, or when a second document follows the first.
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

  # Stores one member of the object envelope under its key. A string member is
  # stored unquoted. Any other member is stored as compact JSON text with each
  # number written from its parsed value (`1.50` becomes `1.5`, `1e2` becomes
  # `100.0`, `-0` becomes `0`), the text Amber gave before this reader. The
  # member may hold up to `MAX_FIELD_DEPTH` nested containers.
  #
  # `JSON::Serializable` calls this for every member, since the class declares
  # no fields. Crystal supplies the source coordinates at its own integer width.
  protected def on_unknown_json_attribute(pull : ::JSON::PullParser, key : String, key_location : Tuple(T, T)) : Nil forall T
    if pull.kind.string?
      @params[key] = pull.read_string
    else
      @params[key] = ::JSON.build do |builder|
        builder.max_nesting = MAX_FIELD_DEPTH.to_i
        copy_value(pull, builder)
      end
    end
  end

  # Copies the value at the parser's position to *builder*, parsing each
  # number so it is written in Crystal's canonical form.
  private def copy_value(pull : ::JSON::PullParser, builder : ::JSON::Builder) : Nil
    case pull.kind
    when .null?
      pull.read_null
      builder.null
    when .bool?
      builder.bool(pull.read_bool)
    when .int?
      builder.number(pull.read_int)
    when .float?
      builder.number(pull.read_float)
    when .string?
      builder.string(pull.read_string)
    when .begin_array?
      builder.array do
        pull.read_array { copy_value(pull, builder) }
      end
    when .begin_object?
      builder.object do
        pull.read_object do |member_key|
          builder.field(member_key) { copy_value(pull, builder) }
        end
      end
    else
      pull.raise("Expected a JSON value")
    end
  end
end
