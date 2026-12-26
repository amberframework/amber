require "../../spec_helper"

module CBORSerializableSpec
  struct ExtraRecord
    include Amber::Schema::CBOR::Serializable
    getter extra : Float64
  end

  struct Address
    include JSON::Serializable
    include Amber::Schema::CBOR::Serializable

    getter city_name : String
    getter postal_code : String

    def initialize(@city_name, @postal_code)
    end
  end

  struct Player
    include JSON::Serializable
    include Amber::Schema::CBOR::Serializable

    getter room_code : String
    getter seat_number : Int32
    getter position_x : Float64
    getter is_grounded : Bool
    getter list_of_pressed_actions : Array(String)
    getter nickname : String?
    getter score : Int64 = 7_i64
    getter home : Address?
    getter scores_by_level : Hash(String, Int64) = {} of String => Int64
    getter extra : JSON::Any?

    @[JSON::Field(key: "kind")]
    getter message_kind : String = "update"

    @[Amber::Schema::CBOR::Field(ignore: true)]
    @[JSON::Field(ignore: true)]
    getter cached_label : String = "not sent"

    def initialize(@room_code, @seat_number, @position_x, @is_grounded, @list_of_pressed_actions,
                   @nickname = nil, @home = nil, @extra = nil)
    end
  end

  class Nested
    include Amber::Schema::CBOR::Serializable

    getter inner : Nested?

    def initialize(@inner)
    end
  end

  struct Keeper
    include Amber::Schema::CBOR::Serializable

    @[Amber::Schema::CBOR::Field(emit_null: true)]
    getter note : String?

    def initialize(@note)
    end
  end

  struct LongKeyed
    include Amber::Schema::CBOR::Serializable

    @[Amber::Schema::CBOR::Field(key: "a_key_that_is_longer_than_the_sixty_four_byte_stack_buffer_for_keys")]
    getter value : Int64

    def initialize(@value)
    end
  end

  struct Account
    include JSON::Serializable
    include Amber::Schema::CBOR::Serializable

    getter email : String

    @[JSON::Field(ignore_serialize: true)]
    getter password_digest : String = ""

    @[JSON::Field(ignore_deserialize: true)]
    getter role : String = "member"

    @[JSON::Field(emit_null: true)]
    getter nickname : String?

    def initialize(@email, @password_digest, @role, @nickname = nil)
    end
  end

  struct Payment
    include JSON::Serializable
    include JSON::Serializable::Strict
    include Amber::Schema::CBOR::Serializable

    getter amount_cents : Int64

    def initialize(@amount_cents)
    end

    protected def after_initialize
      raise Amber::Schema::CBOR::DecodeError.new("amount_cents must be positive") unless amount_cents > 0
    end
  end

  struct Profile
    include JSON::Serializable
    include Amber::Schema::CBOR::Serializable

    getter user_name : String

    @[JSON::Field(ignore_serialize: hides_email?)]
    getter email : String

    def initialize(@user_name, @email, @is_email_hidden : Bool)
    end

    @[JSON::Field(ignore: true)]
    @is_email_hidden : Bool = false

    def hides_email? : Bool
      @is_email_hidden
    end
  end

  @[JSON::Serializable::Options(emit_nulls: true)]
  struct Article
    include JSON::Serializable
    include Amber::Schema::CBOR::Serializable

    getter title : String

    @[JSON::Field(emit_null: false)]
    getter subtitle : String?

    getter summary : String?

    def initialize(@title, @subtitle = nil, @summary = nil)
    end
  end

  IGNORED_FIELD = true

  struct Settings
    include JSON::Serializable
    include Amber::Schema::CBOR::Serializable

    getter shown : String

    @[JSON::Field(ignore: IGNORED_FIELD)]
    getter hidden : String = "secret"

    def initialize(@shown)
    end
  end

  struct Counter
    include Amber::Schema::CBOR::Serializable

    getter total : UInt64

    def initialize(@total)
    end
  end

  class NotFiniteController < Amber::Controller::Base
    def show
      respond_with({"ratio" => JSON::Any.new(Float64::NAN)})
    end
  end

  def self.player : Player
    Player.new("ROOM42", 3, 12.5, true, ["jump", "left"], nickname: "Mo",
      home: Address.new("Concord", "03301"), extra: JSON::Any.new({"level" => JSON::Any.new(2_i64)}))
  end

  def self.decode(bytes : Bytes, max_document_body_bytes : UInt32? = nil) : Player
    Player.from_cbor(IO::Memory.new(bytes), max_document_body_bytes)
  end

  # Joins numbers, strings and byte lists into one document.
  def self.joined(*parts) : Bytes
    io = IO::Memory.new
    parts.each do |part|
      case part
      when Int    then io.write_byte(part.to_u8)
      when String then io.write(part.to_slice)
      when Bytes  then io.write(part)
      end
    end
    io.to_slice
  end

  # A one-field map, {"room_code": <value bytes>}, for rejection cases.
  def self.document_with(field : String, value : Bytes) : Bytes
    io = IO::Memory.new
    Amber::Schema::CBOR.write_head(io, 5_u8, 1_u64)
    Amber::Schema::CBOR.write_text(io, field)
    io.write(value)
    io.to_slice
  end
end

describe Amber::Schema::CBOR::Serializable do
  it "round-trips a typed value" do
    player = CBORSerializableSpec.player
    decoded = CBORSerializableSpec::Player.from_cbor(player.to_cbor)
    decoded.to_json.should eq(player.to_json)
    decoded.cached_label.should eq("not sent")
  end

  it "encodes exactly the bytes the tree encoder writes for the same JSON" do
    player = CBORSerializableSpec.player
    tree = JSON.parse(player.to_json).as_h
    player.to_cbor.should eq(Amber::Schema::CBOR.encode(tree))
    player.cbor_size.should eq(player.to_cbor.size)
  end

  it "decodes what the tree encoder writes" do
    player = CBORSerializableSpec.player
    bytes = Amber::Schema::CBOR.encode(JSON.parse(player.to_json).as_h)
    CBORSerializableSpec.decode(bytes).to_json.should eq(player.to_json)
  end

  it "skips nil fields, or writes null with emit_null" do
    player = CBORSerializableSpec::Player.new("R", 1, 0.0, false, [] of String)
    Amber::Schema::CBOR.decode_object(IO::Memory.new(player.to_cbor)).has_key?("nickname").should be_false
    keeper = CBORSerializableSpec::Keeper.new(nil)
    Amber::Schema::CBOR.decode_object(IO::Memory.new(keeper.to_cbor))["note"].raw.should be_nil
    keeper.cbor_size.should eq(keeper.to_cbor.size)
  end

  it "applies defaults for missing fields and for null on a defaulted field" do
    tree = {
      "room_code" => JSON::Any.new("R"), "seat_number" => JSON::Any.new(1_i64),
      "position_x" => JSON::Any.new(2_i64), "is_grounded" => JSON::Any.new(true),
      "list_of_pressed_actions" => JSON::Any.new([] of JSON::Any), "score" => JSON::Any.new(nil),
    }
    decoded = CBORSerializableSpec.decode(Amber::Schema::CBOR.encode(tree))
    decoded.score.should eq(7)
    decoded.message_kind.should eq("update")
    decoded.position_x.should eq(2.0)
    decoded.nickname.should be_nil
  end

  it "reads keys longer than its key buffer" do
    value = CBORSerializableSpec::LongKeyed.new(5)
    CBORSerializableSpec::LongKeyed.from_cbor(value.to_cbor).value.should eq(5)
  end

  it "skips unknown keys and the tags in front of values" do
    tree = JSON.parse(CBORSerializableSpec.player.to_json).as_h
    tree["unknown_field"] = JSON::Any.new([JSON::Any.new(1_i64)])
    CBORSerializableSpec.decode(Amber::Schema::CBOR.encode(tree)).room_code.should eq("ROOM42")

    tagged = CBORSerializableSpec.document_with("inner", Bytes[0xc1, 0xf6])
    CBORSerializableSpec::Nested.from_cbor(tagged).inner.should be_nil
  end

  describe "rejections, the same as the tree reader's" do
    it "rejects a duplicate known key" do
      bytes = CBORSerializableSpec.joined(0xa2, 0x65, "score", 0x01, 0x65, "score", 0x02)
      expect_raises(Amber::Schema::CBOR::DecodeError, /duplicate map key 'score'/) { CBORSerializableSpec.decode(bytes) }
    end

    it "rejects a duplicate unknown key" do
      bytes = Bytes[0xa2, 0x61, 0x7a, 0x01, 0x61, 0x7a, 0x02]
      expect_raises(Amber::Schema::CBOR::DecodeError, /duplicate map key 'z'/) { CBORSerializableSpec.decode(bytes) }
    end

    it "rejects indefinite-length documents" do
      expect_raises(Amber::Schema::CBOR::DecodeError, /indefinite-length/) { CBORSerializableSpec.decode(Bytes[0xbf, 0xff]) }
    end

    it "rejects trailing data" do
      expect_raises(Amber::Schema::CBOR::DecodeError, /trailing bytes/) do
        CBORSerializableSpec.decode(CBORSerializableSpec.joined(CBORSerializableSpec.player.to_cbor, 0x00))
      end
    end

    it "rejects nesting past the depth limit" do
      inner = Bytes[0xf6]
      40.times { inner = CBORSerializableSpec.document_with("inner", inner) }
      expect_raises(Amber::Schema::CBOR::DecodeError, /nesting exceeds/) { CBORSerializableSpec::Nested.from_cbor(inner) }
    end

    it "rejects a collection past the item limit" do
      bytes = CBORSerializableSpec.document_with("list_of_pressed_actions", Bytes[0x9a, 0x00, 0x01, 0x00, 0x00])
      expect_raises(Amber::Schema::CBOR::DecodeError, /collection exceeds/) { CBORSerializableSpec.decode(bytes) }
    end

    it "rejects a text past the text limit" do
      bytes = CBORSerializableSpec.document_with("room_code", Bytes[0x7a, 0x00, 0x20, 0x00, 0x00])
      expect_raises(Amber::Schema::CBOR::DecodeError, /text string exceeds/) { CBORSerializableSpec.decode(bytes) }
    end

    it "rejects a body past the body limit" do
      reader = Amber::Schema::CBOR::Reader.new(IO::Memory.new(CBORSerializableSpec.player.to_cbor), 16)
      expect_raises(Amber::Schema::CBOR::DecodeError, /body exceeds 16 bytes/) do
        Amber::Schema::CBOR.read_typed(reader, CBORSerializableSpec::Player, reader.read_initial_byte, 0)
      end
    end

    it "raises ParameterLimitExceeded past max_document_body_bytes" do
      expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_document_body_bytes/) do
        CBORSerializableSpec.decode(CBORSerializableSpec.player.to_cbor, 20)
      end
    end

    it "rejects text that is not UTF-8, in a value, a key and a long key" do
      expect_raises(Amber::Schema::CBOR::DecodeError, /not valid UTF-8/) do
        CBORSerializableSpec.decode(CBORSerializableSpec.document_with("room_code", Bytes[0x61, 0xff]))
      end
      expect_raises(Amber::Schema::CBOR::DecodeError, /not valid UTF-8/) do
        CBORSerializableSpec.decode(Bytes[0xa1, 0x61, 0xff, 0x01])
      end
      long_key = Bytes.new(70, 0x61_u8)
      long_key[69] = 0xff_u8
      expect_raises(Amber::Schema::CBOR::DecodeError, /not valid UTF-8/) do
        CBORSerializableSpec.decode(CBORSerializableSpec.joined(0xa1, 0x78, 70, long_key, 0x01))
      end
    end

    it "rejects byte strings" do
      expect_raises(Amber::Schema::CBOR::DecodeError, "Invalid CBOR: byte strings are not a JSON-compatible schema value") do
        CBORSerializableSpec.decode(CBORSerializableSpec.document_with("extra", Bytes[0x41, 0x00]))
      end
      expect_raises(Amber::Schema::CBOR::DecodeError, /expected text string/) do
        CBORSerializableSpec.decode(CBORSerializableSpec.document_with("room_code", Bytes[0x41, 0x00]))
      end
    end

    it "rejects non-finite floats" do
      expect_raises(Amber::Schema::CBOR::DecodeError, /non-finite float/) do
        CBORSerializableSpec.decode(CBORSerializableSpec.document_with("position_x", Bytes[0xfa, 0x7f, 0x80, 0x00, 0x00]))
      end
    end

    it "rejects integers past the field's type" do
      expect_raises(Amber::Schema::CBOR::DecodeError, /integer exceeds Int64/) do
        CBORSerializableSpec.decode(CBORSerializableSpec.document_with("score", Bytes[0x1b, 0xff, 0, 0, 0, 0, 0, 0, 0]))
      end
      expect_raises(Amber::Schema::CBOR::DecodeError, /integer exceeds Int32/) do
        CBORSerializableSpec.decode(CBORSerializableSpec.document_with("seat_number", Bytes[0x1a, 0xff, 0xff, 0xff, 0xff]))
      end
    end

    it "accepts a finite half float in a typed document" do
      decoded = CBORSerializableSpec::ExtraRecord.from_cbor(CBORSerializableSpec.document_with("extra", Bytes[0xf9, 0x3c, 0x00]))
      decoded.extra.should eq(1.0)
    end

    it "rejects an unsupported simple value in the same field" do
      error = expect_raises(Amber::Schema::CBOR::DecodeError) do
        CBORSerializableSpec.decode(CBORSerializableSpec.document_with("extra", Bytes[0xf7]))
      end
      error.message.should eq("Invalid CBOR: unsupported simple or floating-point value")
      error.http_status.should eq(400)
    end

    it "rejects input that ends early" do
      bytes = CBORSerializableSpec.player.to_cbor
      expect_raises(Amber::Schema::CBOR::DecodeError, /unexpected end of input/) do
        CBORSerializableSpec.decode(bytes[0, bytes.size - 3])
      end
    end

    it "rejects a document that is not a map, a wrong value type and a missing field" do
      expect_raises(Amber::Schema::CBOR::DecodeError, /expected map/) { CBORSerializableSpec.decode(Bytes[0x80]) }
      expect_raises(Amber::Schema::CBOR::DecodeError, /expected boolean/) do
        CBORSerializableSpec.decode(CBORSerializableSpec.document_with("is_grounded", Bytes[0x01]))
      end
      expect_raises(Amber::Schema::CBOR::DecodeError, /missing field 'room_code'/) { CBORSerializableSpec.decode(Bytes[0xa0]) }
    end
  end
end

describe "Amber::Schema::CBOR::Serializable and JSON::Field options" do
  it "hides what JSON hides, and writes the nulls JSON writes" do
    account = CBORSerializableSpec::Account.new("a@example.com", "secret-digest", "admin")
    sent = Amber::Schema::CBOR.decode_object(IO::Memory.new(account.to_cbor))
    sent.has_key?("password_digest").should be_false
    sent["nickname"].raw.should be_nil
    sent.should eq(JSON.parse(account.to_json).as_h)
    account.cbor_size.should eq(account.to_cbor.size)
  end

  it "keeps an ignore_deserialize field at its default whatever the body says" do
    body = {"email" => JSON::Any.new("a@example.com"), "role" => JSON::Any.new("admin")}
    CBORSerializableSpec::Account.from_cbor(Amber::Schema::CBOR.encode(body)).role.should eq("member")
  end

  it "runs after_initialize and rejects unknown keys for a Strict type, as JSON does" do
    expect_raises(Amber::Schema::CBOR::DecodeError, /unknown key 'is_admin'/) do
      CBORSerializableSpec::Payment.from_cbor(Amber::Schema::CBOR.encode({"amount_cents" => JSON::Any.new(500_i64), "is_admin" => JSON::Any.new(true)}))
    end
    expect_raises(Amber::Schema::CBOR::DecodeError, /must be positive/) do
      CBORSerializableSpec::Payment.from_cbor(Amber::Schema::CBOR.encode({"amount_cents" => JSON::Any.new(-500_i64)}))
    end
    CBORSerializableSpec::Payment.from_cbor(Amber::Schema::CBOR.encode({"amount_cents" => JSON::Any.new(500_i64)})).amount_cents.should eq(500)
  end

  it "evaluates a runtime ignore_serialize per value, as JSON does" do
    [true, false].each do |is_hidden|
      profile = CBORSerializableSpec::Profile.new("ann", "ann@example.com", is_hidden)
      sent = Amber::Schema::CBOR.decode_object(Amber::Schema::CBOR::ByteReader.new(profile.to_cbor))
      sent.should eq(JSON.parse(profile.to_json).as_h)
      sent.has_key?("email").should eq(!is_hidden)
      profile.cbor_size.should eq(profile.to_cbor.size)
    end
  end

  it "lets a field's emit_null: false win over the type's emit_nulls, as JSON does" do
    article = CBORSerializableSpec::Article.new("t")
    sent = Amber::Schema::CBOR.decode_object(Amber::Schema::CBOR::ByteReader.new(article.to_cbor))
    sent.should eq(JSON.parse(article.to_json).as_h)
    sent.has_key?("subtitle").should be_false
    sent["summary"].raw.should be_nil
    article.cbor_size.should eq(article.to_cbor.size)
  end

  it "reads ignore: from any truthy expression, as JSON does" do
    settings = CBORSerializableSpec::Settings.new("a")
    Amber::Schema::CBOR.decode_object(Amber::Schema::CBOR::ByteReader.new(settings.to_cbor)).should eq(JSON.parse(settings.to_json).as_h)
  end

  it "reads a long key as it arrives, not by its declared length" do
    # A map of one entry whose key declares 1,000,000 bytes, then ends.
    body = Bytes[0xa1, 0x7a, 0x00, 0x0f, 0x42, 0x40]
    before = GC.stats.total_bytes
    expect_raises(Amber::Schema::CBOR::DecodeError, /unexpected end of input/) do
      CBORSerializableSpec::Counter.from_cbor(body)
    end
    (GC.stats.total_bytes - before).should be < 200_000
  end

  it "round-trips a UInt64 past Int64's maximum" do
    counter = CBORSerializableSpec::Counter.new(UInt64::MAX)
    CBORSerializableSpec::Counter.from_cbor(counter.to_cbor).total.should eq(UInt64::MAX)
  end

  it "rejects a duplicate among many unknown keys" do
    io = IO::Memory.new
    Amber::Schema::CBOR.write_head(io, 5_u8, 2_001_u64)
    2_000.times do |index|
      Amber::Schema::CBOR.write_text(io, "k#{index}")
      Amber::Schema::CBOR.write_int(io, 0_i64)
    end
    Amber::Schema::CBOR.write_text(io, "k7")
    Amber::Schema::CBOR.write_int(io, 0_i64)
    expect_raises(Amber::Schema::CBOR::DecodeError, /duplicate map key 'k7'/) do
      CBORSerializableSpec::Counter.from_cbor(io.to_slice)
    end
  end
end

describe "Amber::Schema::CBOR one copy per value" do
  it "rejects a NaN while sizing a response, before any byte is written" do
    output = IO::Memory.new
    request = HTTP::Request.new("GET", "/ratio", HTTP::Headers{"Accept" => "application/cbor"})
    context = HTTP::Server::Context.new(request, HTTP::Server::Response.new(output))
    controller = CBORSerializableSpec::NotFiniteController.new(context)
    controller.run_before_filter(:show)
    expect_raises(ArgumentError, /non-finite/) { controller.show }
    output.size.should eq(0)
  end

  it "applies every rejection to pooled map keys, past the first 16" do
    duplicate = IO::Memory.new
    Amber::Schema::CBOR.write_head(duplicate, 5_u8, 21_u64)
    20.times do |index|
      Amber::Schema::CBOR.write_text(duplicate, "key#{index}")
      Amber::Schema::CBOR.write_int(duplicate, 0_i64)
    end
    Amber::Schema::CBOR.write_text(duplicate, "key18")
    Amber::Schema::CBOR.write_int(duplicate, 0_i64)
    expect_raises(Amber::Schema::CBOR::DecodeError, /duplicate map key 'key18'/) do
      Amber::Schema::CBOR.decode_object(IO::Memory.new(duplicate.to_slice))
    end

    invalid = IO::Memory.new
    Amber::Schema::CBOR.write_head(invalid, 5_u8, 18_u64)
    17.times do |index|
      Amber::Schema::CBOR.write_text(invalid, "key#{index}")
      Amber::Schema::CBOR.write_int(invalid, 0_i64)
    end
    invalid.write(Bytes[0x62, 0x61, 0xff, 0x00])
    expect_raises(Amber::Schema::CBOR::DecodeError, /not valid UTF-8/) do
      Amber::Schema::CBOR.decode_object(IO::Memory.new(invalid.to_slice))
    end
  end

  it "sizes a COSE message exactly" do
    provider = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 3_u8), "size-check")
    message = Amber::Schema::COSE.seal0(Amber::Schema::CBOR.encode({"a" => JSON::Any.new(1_i64)}), provider)
    message.encoded_size.should eq(message.to_bytes.size)
  end

  it "decodes a text longer than one read chunk" do
    long_text = "x" * 70_000
    data = {"note" => JSON::Any.new(long_text)}
    Amber::Schema::CBOR.decode_object(IO::Memory.new(Amber::Schema::CBOR.encode(data)))["note"].as_s.should eq(long_text)
  end

  it "sizes encode exactly and orders keys length-first, then bytewise, at any map size" do
    data = {} of String => JSON::Any
    40.times { |index| data["key#{39 - index}"] = JSON::Any.new(index.to_i64) }
    data["b"] = JSON::Any.new(1.5)
    data["a"] = JSON::Any.new(-300_i64)
    bytes = Amber::Schema::CBOR.encode(data)
    Amber::Schema::CBOR.encoded_size(JSON::Any.new(data)).should eq(bytes.size)
    decoded_keys = Amber::Schema::CBOR.decode_object(IO::Memory.new(bytes)).keys
    decoded_keys.should eq(data.keys.sort_by { |key| {key.bytesize, key} })

    small = {"bb" => JSON::Any.new(1_i64), "a" => JSON::Any.new(2_i64), "ab" => JSON::Any.new(3_i64)}
    Amber::Schema::CBOR.decode_object(IO::Memory.new(Amber::Schema::CBOR.encode(small))).keys.should eq(["a", "ab", "bb"])
  end
end
