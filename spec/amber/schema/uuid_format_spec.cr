require "../../spec_helper"

# A `format: "uuid"` field, a typed `UUID` field and `Validator::Format` accept
# the same spellings (#1955, #2251): all call `TypeCoercion.parse_uuid?`.

private class UuidFormatSchema1955 < Amber::Schema::Definition
  field :reference, String, format: "uuid"
end

private class TypedUuidSchema1955 < Amber::Schema::Definition
  field :reference, UUID
end

private VALID_HYPHENATED_1955 = "550e8400-e29b-41d4-a716-446655440000"

# The URN form with the separator at byte *offset* of the 36-byte payload
# (8, 13, 18 or 23) replaced by an underscore.
private def urn_with_wrong_separator_1955(offset : UInt8) : String
  payload = VALID_HYPHENATED_1955.to_slice.dup
  payload[offset] = '_'.ord.to_u8
  "urn:uuid:#{String.new(payload)}"
end

private def format_errors_1955(text : String) : Array(String)
  UuidFormatSchema1955.new({"reference" => JSON::Any.new(text)}).validate.errors.map { |error| error.message.to_s }
end

private def typed_field_accepts_1955?(text : String) : Bool
  TypedUuidSchema1955.new({"reference" => JSON::Any.new(text)}).validate.success?
end

private INVALID_FORMAT_MESSAGE_1955 = "Field 'reference' has invalid format. Expected UUID"

describe "format: \"uuid\"" do
  context "at the boundary: every spelling a typed UUID field accepts" do
    it "accepts 32 hex digits, the hyphenated form and the lowercase URN, in either case" do
      ["550e8400e29b41d4a716446655440000",
       "550E8400E29B41D4A716446655440000",
       VALID_HYPHENATED_1955,
       VALID_HYPHENATED_1955.upcase,
       "urn:uuid:#{VALID_HYPHENATED_1955}",
       "urn:uuid:#{VALID_HYPHENATED_1955.upcase}"].each do |text|
        typed_field_accepts_1955?(text).should be_true
        format_errors_1955(text).should be_empty
      end
    end
  end

  context "just past the boundary: a URN with a wrong separator" do
    {8_u8, 13_u8, 18_u8, 23_u8}.each do |offset|
      it "refuses an underscore at payload byte #{offset}, as a typed UUID field does" do
        text = urn_with_wrong_separator_1955(offset)
        text.bytesize.should eq 45
        typed_field_accepts_1955?(text).should be_false
        format_errors_1955(text).should eq [INVALID_FORMAT_MESSAGE_1955]
      end
    end
  end

  context "just past the boundary: other spellings a typed UUID field refuses" do
    it "refuses each one with the format error" do
      ["550e8400e29b41d4a71644665544000",
       "550e8400-e29b-41d4-a716-44665544000",
       "550e8400-e29b-41d4-a716-4466554400000",
       "urn:uuid:550e8400-e29b-41d4-a716-44665544000",
       "urn:guid:#{VALID_HYPHENATED_1955}",
       "550e8400_e29b-41d4-a716-446655440000",
       "urn:uuid:550e8400ée29b-41d4-a716-446655440000",
       ""].each do |text|
        typed_field_accepts_1955?(text).should be_false
        format_errors_1955(text).should eq [INVALID_FORMAT_MESSAGE_1955]
      end
    end
  end

  context "when the field is missing" do
    it "gives no format error for an optional field" do
      UuidFormatSchema1955.new({} of String => JSON::Any).validate.errors.should be_empty
    end
  end
end

private def validator_errors_2251(text : String) : Array(String)
  data = {"reference" => JSON::Any.new(text)}
  result = Amber::Schema::LegacyResult.new(true, data)
  context = Amber::Schema::Validator::Context.new(data, result, UuidFormatSchema1955.new(data))
  Amber::Schema::Validator::Format.new("reference", :uuid).validate(context)
  result.errors.map { |error| error.message.to_s }
end

private VALIDATOR_MESSAGE_2251 = "Field 'reference' has invalid format. Expected uuid"

# *text* with the byte at *offset* replaced by *byte*.
private def with_byte_2251(text : String, offset : UInt8, byte : UInt8) : String
  bytes = text.to_slice.dup
  bytes[offset] = byte
  String.new(bytes)
end

private COMPACT_2251 = "550e8400e29b41d4a716446655440000"

private ACCEPTED_SPELLINGS_2251 = [
  COMPACT_2251,
  COMPACT_2251.upcase,
  VALID_HYPHENATED_1955,
  VALID_HYPHENATED_1955.upcase,
  "urn:uuid:#{VALID_HYPHENATED_1955}",
  "urn:uuid:#{VALID_HYPHENATED_1955.upcase}",
  "URN:UUID:#{VALID_HYPHENATED_1955}",
  "Urn:Uuid:#{VALID_HYPHENATED_1955}",
  "urn:UUID:#{VALID_HYPHENATED_1955.upcase}",
  "uRn:uUiD:#{VALID_HYPHENATED_1955}",
]

# One byte short of and past each length, the URN prefix on the compact form,
# and each byte of the prefix that is not a letter of it.
private REFUSED_SPELLINGS_2251 = [
  "",
  COMPACT_2251[0, 31],
  "#{COMPACT_2251}0",
  VALID_HYPHENATED_1955[0, 35],
  "#{VALID_HYPHENATED_1955}0",
  "urn:uuid:#{VALID_HYPHENATED_1955[0, 35]}",
  "urn:uuid:#{VALID_HYPHENATED_1955}0",
  "urn:uuid:#{COMPACT_2251}",
  "URN:GUID:#{VALID_HYPHENATED_1955}",
  "urn;uuid:#{VALID_HYPHENATED_1955}",
  "urn:uuid;#{VALID_HYPHENATED_1955}",
  with_byte_2251("urn:uuid:#{VALID_HYPHENATED_1955}", 7_u8, 0xFF_u8),
  "urn:uuid:550e8400ée29b-41d4-a716-446655440000",
  "550e8400ée29b-41d4-a716-446655440000",
]

# A comma, a full stop, NUL, DEL, an underscore, and two bytes that make the
# text invalid UTF-8: a lone continuation byte and a byte UTF-8 never uses.
private WRONG_SEPARATORS_2251 = {0x2C_u8, 0x2E_u8, 0x00_u8, 0x7F_u8, 0x5F_u8, 0x80_u8, 0xFF_u8}

# Checks *text* on the three paths.
private def assert_three_paths_2251(text : String, accepted : Bool, file = __FILE__, line = __LINE__) : Nil
  label = text.inspect
  typed_field_accepts_1955?(text).should eq(accepted), failure_message: "typed UUID field: #{label}", file: file, line: line
  format_errors_1955(text).should eq(accepted ? [] of String : [INVALID_FORMAT_MESSAGE_1955]), failure_message: "format: \"uuid\": #{label}", file: file, line: line
  validator_errors_2251(text).should eq(accepted ? [] of String : [VALIDATOR_MESSAGE_2251]), failure_message: "Validator::Format: #{label}", file: file, line: line
end

describe "one UUID rule on three paths (#2251)" do
  context "at the boundary: each accepted spelling" do
    it "is accepted by a typed field, format: \"uuid\" and Validator::Format" do
      ACCEPTED_SPELLINGS_2251.each { |text| assert_three_paths_2251(text, true) }
    end

    it "spells the same UUID" do
      ACCEPTED_SPELLINGS_2251.each do |text|
        Amber::Schema::TypeCoercion.parse_uuid?(text).should eq UUID.new(VALID_HYPHENATED_1955)
      end
    end
  end

  context "just past the boundary: each refused spelling" do
    it "is refused by all three" do
      REFUSED_SPELLINGS_2251.each { |text| assert_three_paths_2251(text, false) }
    end

    it "refuses every wrong byte at every separator of the hyphenated form and the URN" do
      {VALID_HYPHENATED_1955, "urn:uuid:#{VALID_HYPHENATED_1955}", "URN:UUID:#{VALID_HYPHENATED_1955}"}.each do |base|
        prefix_size = (base.bytesize - 36).to_u8
        {8_u8, 13_u8, 18_u8, 23_u8}.each do |offset|
          WRONG_SEPARATORS_2251.each do |byte|
            assert_three_paths_2251(with_byte_2251(base, prefix_size + offset, byte), false)
          end
        end
      end
    end
  end
end
