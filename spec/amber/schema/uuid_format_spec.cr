require "../../spec_helper"

# A `format: "uuid"` string field and a typed `UUID` field accept the same
# spellings (#1955): both go through `TypeCoercion.parse_uuid?`.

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
       "URN:UUID:#{VALID_HYPHENATED_1955}",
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
