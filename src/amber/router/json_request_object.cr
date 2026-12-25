require "json"

# Reads a request directly into string params. RFC 8259 section 9 permits
# Amber to limit nesting inside each field independently of its envelope.
#
# `.read` and `.pull_parser` are the only ways in. The member reader that
# `JSON::Serializable` drives is the private `MemberReader`, so this class has
# no `.new(pull)`, `.from_json` or `#to_json` that would skip the depth limit,
# the whole-body check and `_json`.
class Amber::Router::JSONRequestObject
  MAX_FIELD_DEPTH = 512_u16

  # Opens a pull parser over *body* with Amber's request nesting limit. An
  # object envelope does not count, so each of its members may hold
  # `MAX_FIELD_DEPTH` containers; any other root counts as the first of its
  # `MAX_FIELD_DEPTH` containers. A plain-value root must be the whole body:
  # a second token after it raises `JSON::ParseException` here. So does a body
  # without a value, or with a raw NUL anywhere: the standard lexer takes that
  # byte for the end of its input, so it would accept `{}` followed by one.
  # The field reader, `Params#json_as` and the schema reader share it.
  def self.pull_parser(body : String) : ::JSON::PullParser
    refuse_raw_nul(body)
    pull = ::JSON::PullParser.new(body)
    pull.raise("Expected a JSON value") if pull.kind.eof?
    pull.max_nesting = pull.kind.begin_object? ? MAX_FIELD_DEPTH.to_i + 1 : MAX_FIELD_DEPTH.to_i
    require_single_scalar(pull, body) unless pull.kind.begin_object? || pull.kind.begin_array?
    pull
  end

  # Reads one JSON document into params. `_json` holds the whole body. When
  # the root is an object, the private member reader stores each member under
  # its key, and an empty object gives no params at all; any other root gives
  # only `_json`. Raises `JSON::ParseException` past the
  # `.pull_parser` depth, on incomplete input, or when a second value follows
  # the first.
  def self.read(body : String) : self
    pull = pull_parser(body)
    object_root = pull.kind.begin_object?
    if object_root
      params = MemberReader.new(pull).params
    else
      pull.skip
      params = Amber::Router::Types::Params.new
    end
    pull.raise("Expected the end of the JSON body") unless pull.kind.eof?
    params["_json"] ||= body unless object_root && params.empty?
    new(params)
  end

  # A top-level plain value can leave the pull reader at EOF while another
  # token remains, so the lexer confirms the value is the whole body.
  private def self.require_single_scalar(pull : ::JSON::PullParser, body : String) : Nil
    lexer = ::JSON::Lexer.new(body)
    lexer.next_token
    pull.raise("Expected the end of the JSON body") unless lexer.next_token.kind.eof?
  end

  # RFC 8259 allows a NUL in a string only as the escape `\u0000`, and nowhere
  # else (sections 2 and 7). No other UTF-8 character contains the byte zero.
  private def self.refuse_raw_nul(body : String) : Nil
    index = body.byte_index(0)
    return unless index

    text_before = body.byte_slice(0, index)
    column = text_before.size - (text_before.rindex('\n') || -1)
    raise ::JSON::ParseException.new("Unexpected raw NUL", text_before.count('\n') + 1, column)
  end

  private def initialize(@params : Amber::Router::Types::Params)
  end

  # Returns the document and its object members in the router's string format.
  def to_params : Amber::Router::Types::Params
    @params
  end

  # Reads the members of an object envelope. Only `.read` builds one, from the
  # pull parser `.pull_parser` opened, so its generated `.new(pull)` never sees
  # a parser without Amber's limits.
  private class MemberReader
    include ::JSON::Serializable

    @[::JSON::Field(ignore: true)]
    getter params : Amber::Router::Types::Params = Amber::Router::Types::Params.new

    # Stores one member of the object envelope under its key. A string member is
    # stored unquoted. Any other member is stored as compact JSON text with each
    # number written from its parsed value (`1.50` becomes `1.5`, `1e2` becomes
    # `100.0`, `-0` becomes `0`), the text Amber gave before this reader. The
    # member may hold up to `MAX_FIELD_DEPTH` nested containers.
    #
    # `JSON::Serializable` calls this for every member, since the reader
    # declares no fields. Crystal supplies the source coordinates at its own
    # integer width.
    # collar: none, JSON::Serializable calls it; the `JSONRequestObject.read` specs cover it at 512 and 513 containers.
    protected def on_unknown_json_attribute(pull : ::JSON::PullParser, key : String, key_location : Tuple(T, T)) : Nil forall T
      if pull.kind.string?
        params[key] = pull.read_string
      else
        params[key] = ::JSON.build do |builder|
          builder.max_nesting = MAX_FIELD_DEPTH.to_i
          copy_value(pull, builder)
        end
      end
    end

    # Copies the value at the parser's position to *builder*, parsing each
    # number so it is written in Crystal's canonical form.
    # collar: none, `#on_unknown_json_attribute` calls it; the `JSONRequestObject.read` specs cover it at 512 and 513 containers.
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
end
