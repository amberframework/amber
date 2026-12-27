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

private def validator_errors_2251(text : String) : Array({String, String})
  data = {"reference" => JSON::Any.new(text)}
  result = Amber::Schema::LegacyResult.new(true, data)
  context = Amber::Schema::Validator::Context.new(data, result, UuidFormatSchema1955.new(data))
  Amber::Schema::Validator::Format.new("reference", :uuid).validate(context)
  result.errors.map { |error| {error.class.name, error.message.to_s} }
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

# Checks *text* on the three paths, with the exact error class and message.
private def assert_three_paths_2251(text : String, accepted : Bool, file = __FILE__, line = __LINE__) : Nil
  label = text.inspect
  typed_field_errors_2251(text).should eq(accepted ? [] of {String, String} : [{"Amber::Schema::TypeMismatchError", TYPED_UUID_ERROR_MESSAGE_2251}]), failure_message: "typed UUID field: #{label}", file: file, line: line
  UuidFormatSchema1955.new({"reference" => JSON::Any.new(text)}).validate.errors.map { |error| {error.class.name, error.message.to_s} }.should eq(accepted ? [] of {String, String} : [{"Amber::Schema::InvalidFormatError", INVALID_FORMAT_MESSAGE_1955}]), failure_message: "format: \"uuid\": #{label}", file: file, line: line
  validator_errors_2251(text).should eq(accepted ? [] of {String, String} : [{"Amber::Schema::InvalidFormatError", VALIDATOR_MESSAGE_2251}]), failure_message: "Validator::Format: #{label}", file: file, line: line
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

private TYPED_UUID_ERROR_MESSAGE_2251 = "Field 'reference' must be of type UUID, got String"

private def typed_field_errors_2251(text : String) : Array({String, String})
  TypedUuidSchema1955.new({"reference" => JSON::Any.new(text)}).validate.errors.map { |error| {error.class.name, error.message.to_s} }
end

# Outcome from running one schema path on a proof input.
private struct UuidPathOutcome2251
  getter accepted : Bool
  getter error_classes : Array(String)
  getter error_messages : Array(String)
  getter normalized_value : String?

  def initialize(
    @accepted : Bool,
    @error_classes : Array(String),
    @error_messages : Array(String),
    @normalized_value : String? = nil,
  )
  end
end

# One case in the shared UUID rule proof space, carrying literal expected facts.
private struct UuidProofCase2251
  getter category : String
  getter label : String
  getter data : Hash(String, JSON::Any)
  getter text : String?
  getter expected_accepted : Bool
  getter expected_canonical : String?

  def initialize(
    @category : String,
    @label : String,
    @data : Hash(String, JSON::Any),
    @text : String?,
    @expected_accepted : Bool,
    @expected_canonical : String? = nil,
  )
  end
end

private def uuid_string_case_2251(category : String, label : String, text : String, expected_accepted : Bool, expected_canonical : String? = nil) : UuidProofCase2251
  UuidProofCase2251.new(
    category: category,
    label: label,
    data: {"reference" => JSON::Any.new(text)},
    text: text,
    expected_accepted: expected_accepted,
    expected_canonical: expected_canonical,
  )
end

private def run_typed_uuid_path_2251(data : Hash(String, JSON::Any)) : UuidPathOutcome2251
  result = TypedUuidSchema1955.new(data).validate
  validated = result.data
  normalized = if result.success? && validated
                 if field_value = validated["reference"]?
                   field_value.as_s?
                 end
               end
  UuidPathOutcome2251.new(
    accepted: result.success?,
    error_classes: result.errors.map(&.class.name),
    error_messages: result.errors.map { |error| error.message.to_s },
    normalized_value: normalized,
  )
end

private def run_format_option_path_2251(data : Hash(String, JSON::Any)) : UuidPathOutcome2251
  result = UuidFormatSchema1955.new(data).validate
  validated = result.data
  normalized = if result.success? && validated
                 if field_value = validated["reference"]?
                   field_value.as_s?
                 end
               end
  UuidPathOutcome2251.new(
    accepted: result.success?,
    error_classes: result.errors.map(&.class.name),
    error_messages: result.errors.map { |error| error.message.to_s },
    normalized_value: normalized,
  )
end

private def run_validator_format_path_2251(data : Hash(String, JSON::Any)) : UuidPathOutcome2251
  result = Amber::Schema::LegacyResult.new(true, data)
  context = Amber::Schema::Validator::Context.new(data, result, UuidFormatSchema1955.new(data))
  Amber::Schema::Validator::Format.new("reference", Amber::Schema::Validator::Format::FormatType::UUID).validate(context)
  normalized = if field_value = data["reference"]?
                 field_value.as_s?
               end
  UuidPathOutcome2251.new(
    accepted: result.success,
    error_classes: result.errors.map(&.class.name),
    error_messages: result.errors.map { |error| error.message.to_s },
    normalized_value: normalized,
  )
end

# Swaps the bytes at *left_offset* and *right_offset* in *text*.
private def swap_bytes_2251(text : String, left_offset : UInt8, right_offset : UInt8) : String
  bytes = text.to_slice.dup
  bytes[left_offset], bytes[right_offset] = bytes[right_offset], bytes[left_offset]
  String.new(bytes)
end

# Builds the 9-byte `urn:uuid:` prefix for *letter_case_mask* (`0_u8..127_u8`),
# toggling each of the 7 ASCII letter positions while keeping both colons fixed.
private def urn_prefix_for_mask_2251(letter_case_mask : UInt8) : String
  bytes = Amber::Schema::TypeCoercion::UUIDRule::URN_PREFIX.to_slice.dup
  letter_offsets = {0_u8, 1_u8, 2_u8, 4_u8, 5_u8, 6_u8, 7_u8}
  letter_offsets.each_with_index do |offset, bit_index|
    if ((letter_case_mask >> bit_index.to_u8) & 1_u8) == 1_u8
      bytes[offset] = bytes[offset] - 32_u8
    end
  end
  String.new(bytes)
end

# Builds the full small proof space from the shared UUIDRule declaration and
# literal expected outcomes from RFC 9562 section 4, RFC 8141 section 3.1,
# and issue #2251.
private def build_uuid_proof_cases_2251 : Array(UuidProofCase2251)
  cases = [] of UuidProofCase2251
  canonical = "550e8400-e29b-41d4-a716-446655440000"
  compact_lower = "550e8400e29b41d4a716446655440000"
  compact_upper = "550E8400E29B41D4A716446655440000"
  compact_mixed = "550e8400E29b41D4a716446655440000"
  hyphen_lower = "550e8400-e29b-41d4-a716-446655440000"
  hyphen_upper = "550E8400-E29B-41D4-A716-446655440000"
  hyphen_mixed = "550e8400-E29b-41D4-a716-446655440000"

  # 1. Letter case: compact, hyphenated, all 128 URN prefix case combinations,
  #    URN hex cases, and hex-digit class edges across all forms.
  [
    {"compact lower", compact_lower},
    {"compact upper", compact_upper},
    {"compact mixed", compact_mixed},
    {"hyphenated lower", hyphen_lower},
    {"hyphenated upper", hyphen_upper},
    {"hyphenated mixed", hyphen_mixed},
  ].each do |label, text|
    cases << uuid_string_case_2251("letter-case", label, text, true, canonical)
  end

  128_u8.times do |mask|
    prefix = urn_prefix_for_mask_2251(mask)
    cases << uuid_string_case_2251("letter-case", "urn prefix mask #{mask} (#{prefix})", "#{prefix}#{hyphen_lower}", true, canonical)
  end

  [
    {"urn lower prefix + upper hex", "urn:uuid:#{hyphen_upper}"},
    {"urn lower prefix + mixed hex", "urn:uuid:#{hyphen_mixed}"},
    {"urn upper prefix + upper hex", "URN:UUID:#{hyphen_upper}"},
    {"urn upper prefix + mixed hex", "URN:UUID:#{hyphen_mixed}"},
    {"urn mixed prefix + upper hex", "Urn:uUiD:#{hyphen_upper}"},
    {"urn mixed prefix + mixed hex", "uRn:UuId:#{hyphen_mixed}"},
  ].each do |label, text|
    cases << uuid_string_case_2251("letter-case", label, text, true, canonical)
  end

  # Hex-digit character class edges: '0', '9', 'a', 'f', 'A', 'F'.
  [
    {"all-0", "0", "00000000-0000-0000-0000-000000000000"},
    {"all-9", "9", "99999999-9999-9999-9999-999999999999"},
    {"all-a", "a", "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"},
    {"all-f", "f", "ffffffff-ffff-ffff-ffff-ffffffffffff"},
    {"all-A", "A", "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"},
    {"all-F", "F", "ffffffff-ffff-ffff-ffff-ffffffffffff"},
  ].each do |label, digit, expected_uuid|
    compact_edge = digit * 32
    hyphen_edge = "#{digit * 8}-#{digit * 4}-#{digit * 4}-#{digit * 4}-#{digit * 12}"
    cases << uuid_string_case_2251("letter-case", "compact #{label}", compact_edge, true, expected_uuid)
    cases << uuid_string_case_2251("letter-case", "hyphenated #{label}", hyphen_edge, true, expected_uuid)
    cases << uuid_string_case_2251("letter-case", "urn lower #{label}", "urn:uuid:#{hyphen_edge}", true, expected_uuid)
    cases << uuid_string_case_2251("letter-case", "urn upper #{label}", "URN:UUID:#{hyphen_edge}", true, expected_uuid)
  end

  # 2. Lengths: empty, prefix-only, one step below/above each form, compact with
  #    URN prefix (41 bytes), and >255 wrap-around lengths (256 + 32/36/45).
  [
    {"len 0 (empty)", ""},
    {"len 1", "0"},
    {"len 9 (prefix only)", "urn:uuid:"},
    {"len 31 (compact - 1)", compact_lower[0, 31]},
    {"len 33 (compact + 1)", "#{compact_lower}0"},
    {"len 34 (between compact and hyphenated)", "#{compact_lower}00"},
    {"len 35 (hyphenated - 1)", hyphen_lower[0, 35]},
    {"len 37 (hyphenated + 1)", "#{hyphen_lower}0"},
    {"len 41 (urn lower + compact)", "urn:uuid:#{compact_lower}"},
    {"len 41 (urn upper + compact)", "URN:UUID:#{compact_lower}"},
    {"len 43 (between hyphenated and urn)", "urn:uuid:#{hyphen_lower[0, 34]}"},
    {"len 44 (urn - 1)", "urn:uuid:#{hyphen_lower[0, 35]}"},
    {"len 46 (urn lower + 1)", "urn:uuid:#{hyphen_lower}0"},
    {"len 46 (urn upper + 1)", "URN:UUID:#{hyphen_lower}0"},
    {"len 288 (256 + 32 wrap-around)", "#{"0" * 256}#{compact_lower}"},
    {"len 292 (256 + 36 wrap-around)", "#{"0" * 256}#{hyphen_lower}"},
    {"len 301 (256 + 45 wrap-around)", "#{"0" * 256}urn:uuid:#{hyphen_lower}"},
  ].each do |label, text|
    cases << uuid_string_case_2251("length", label, text, false)
  end

  # 3. Hyphen places: wrong separator bytes at each offset in hyphenated and
  #    both URN cases, plus shifted/misplaced hyphens and missing hyphens.
  wrong_separator_bytes = {
    0x2C_u8, 0x2E_u8, 0x00_u8, 0x7F_u8, 0x5F_u8,
    0x80_u8, 0xFF_u8, '0'.ord.to_u8, ' '.ord.to_u8,
  }
  {
    {"hyphenated", hyphen_lower, 0_u8},
    {"urn lower", "urn:uuid:#{hyphen_lower}", Amber::Schema::TypeCoercion::UUIDRule::URN_PREFIX_BYTES},
    {"urn upper", "URN:UUID:#{hyphen_lower}", Amber::Schema::TypeCoercion::UUIDRule::URN_PREFIX_BYTES},
  }.each do |form_label, base, prefix_bytes|
    Amber::Schema::TypeCoercion::UUIDRule::HYPHEN_OFFSETS.each do |offset|
      wrong_separator_bytes.each do |byte|
        mutated = with_byte_2251(base, prefix_bytes + offset, byte)
        cases << uuid_string_case_2251("hyphen-place", "#{form_label} offset #{offset} byte 0x#{byte.to_s(16)}", mutated, false)
      end
    end
  end

  Amber::Schema::TypeCoercion::UUIDRule::HYPHEN_OFFSETS.each do |offset|
    cases << uuid_string_case_2251("hyphen-place", "hyphenated shifted left from #{offset}", swap_bytes_2251(hyphen_lower, offset - 1_u8, offset), false)
    cases << uuid_string_case_2251("hyphen-place", "hyphenated shifted right from #{offset}", swap_bytes_2251(hyphen_lower, offset, offset + 1_u8), false)
    urn_offset = Amber::Schema::TypeCoercion::UUIDRule::URN_PREFIX_BYTES + offset
    cases << uuid_string_case_2251("hyphen-place", "urn shifted left from #{offset}", swap_bytes_2251("urn:uuid:#{hyphen_lower}", urn_offset - 1_u8, urn_offset), false)
    cases << uuid_string_case_2251("hyphen-place", "urn shifted right from #{offset}", swap_bytes_2251("urn:uuid:#{hyphen_lower}", urn_offset, urn_offset + 1_u8), false)
  end
  cases << uuid_string_case_2251("hyphen-place", "hyphen inside 32-byte compact", with_byte_2251(compact_lower, 8_u8, Amber::Schema::TypeCoercion::UUIDRule::HYPHEN_BYTE), false)
  cases << uuid_string_case_2251("hyphen-place", "36 hex digits without hyphens", "0" * 36, false)

  # 4. Wrong characters: hex byte-class edges, controls, invalid UTF-8,
  #    multibyte UTF-8, every hyphenated group, and every URN prefix offset.
  wrong_hex_bytes = {
    0x2F_u8, # '/' just below '0'
    0x3A_u8, # ':' just above '9'
    0x40_u8, # '@' just below 'A'
    0x47_u8, # 'G' just above 'F'
    0x60_u8, # '`' just below 'a'
    0x67_u8, # 'g' just above 'f'
    0x00_u8, # NUL (C0)
    0x0A_u8, # LF (C0)
    0x1F_u8, # US (C0 edge)
    0x20_u8, # space
    0x7F_u8, # DEL
    0x80_u8, # invalid UTF-8 continuation
    0xC0_u8, # invalid UTF-8 overlong lead
    0xFF_u8, # invalid UTF-8 byte
  }
  {
    {"compact first", compact_lower, 0_u8},
    {"compact last", compact_lower, 31_u8},
    {"hyphenated first", hyphen_lower, 0_u8},
    {"hyphenated last", hyphen_lower, 35_u8},
    {"urn payload first", "urn:uuid:#{hyphen_lower}", 9_u8},
    {"urn payload last", "urn:uuid:#{hyphen_lower}", 44_u8},
  }.each do |pos_label, base, offset|
    wrong_hex_bytes.each do |byte|
      cases << uuid_string_case_2251("wrong-char", "#{pos_label} byte 0x#{byte.to_s(16)}", with_byte_2251(base, offset, byte), false)
    end
  end

  {0_u8, 9_u8, 14_u8, 19_u8, 24_u8}.each do |group_offset|
    cases << uuid_string_case_2251("wrong-char", "hyphenated group offset #{group_offset}", with_byte_2251(hyphen_lower, group_offset, 'g'.ord.to_u8), false)
    urn_group_offset = Amber::Schema::TypeCoercion::UUIDRule::URN_PREFIX_BYTES + group_offset
    cases << uuid_string_case_2251("wrong-char", "urn group offset #{group_offset}", with_byte_2251("urn:uuid:#{hyphen_lower}", urn_group_offset, 'g'.ord.to_u8), false)
  end

  [
    {"compact 2-byte UTF-8 same char count (33 bytes)", "\u00E9#{compact_lower[1..]}"},
    {"compact 2-byte UTF-8 same byte count (32 bytes)", "\u00E9#{compact_lower[2..]}"},
    {"hyphenated 2-byte UTF-8 same char count (37 bytes)", "\u00E9#{hyphen_lower[1..]}"},
    {"hyphenated 2-byte UTF-8 same byte count (36 bytes)", "\u00E9#{hyphen_lower[2..]}"},
    {"urn 2-byte UTF-8 same char count (46 bytes)", "urn:uuid:\u00E9#{hyphen_lower[1..]}"},
    {"urn 2-byte UTF-8 same byte count (45 bytes)", "urn:uuid:\u00E9#{hyphen_lower[2..]}"},
    {"another URN namespace, lower case", "urn:guid:#{hyphen_lower}"},
    {"another URN namespace, upper case", "URN:GUID:#{hyphen_lower}"},
  ].each do |label, text|
    cases << uuid_string_case_2251("wrong-char", label, text, false)
  end

  urn_base = "urn:uuid:#{hyphen_lower}"
  wrong_prefix_letter_bytes = {'x'.ord.to_u8, 'X'.ord.to_u8, 0x00_u8, 0x7F_u8, 0x80_u8, 0xFF_u8}
  {0_u8, 1_u8, 2_u8, 4_u8, 5_u8, 6_u8, 7_u8}.each do |offset|
    wrong_prefix_letter_bytes.each do |byte|
      cases << uuid_string_case_2251("wrong-char", "urn prefix offset #{offset} byte 0x#{byte.to_s(16)}", with_byte_2251(urn_base, offset, byte), false)
    end
  end

  # Colon positions (3 and 8): include 0x1A (SUB, whose `| 0x20` equals ':').
  wrong_prefix_colon_bytes = {'9'.ord.to_u8, ';'.ord.to_u8, 0x1A_u8, '-'.ord.to_u8, 0x00_u8, 0x7F_u8, 0x80_u8, 0xFF_u8}
  {3_u8, 8_u8}.each do |offset|
    wrong_prefix_colon_bytes.each do |byte|
      cases << uuid_string_case_2251("wrong-char", "urn colon offset #{offset} byte 0x#{byte.to_s(16)}", with_byte_2251(urn_base, offset, byte), false)
    end
  end

  # 5. Missing and nil values on optional fields.
  cases << UuidProofCase2251.new(
    category: "missing-value",
    label: "absent field",
    data: {} of String => JSON::Any,
    text: nil,
    expected_accepted: true,
  )
  cases << UuidProofCase2251.new(
    category: "missing-value",
    label: "explicit nil value",
    data: {"reference" => JSON::Any.new(nil)},
    text: nil,
    expected_accepted: true,
  )

  cases
end

# Checks plain-word rules after one step of the proof walk.
private def check_uuid_proof_step_2251(proof_case : UuidProofCase2251, file : String = __FILE__, line : Int32 = __LINE__) : Nil
  typed = run_typed_uuid_path_2251(proof_case.data)
  format_option = run_format_option_path_2251(proof_case.data)
  validator = run_validator_format_path_2251(proof_case.data)
  context_label = "[#{proof_case.category}: #{proof_case.label}]"

  # Plain-word rule 1: all three schema paths agree on whether the input is accepted.
  (typed.accepted == format_option.accepted && typed.accepted == validator.accepted).should be_true,
    failure_message: "Rule failed: all three schema paths agree on whether the input is accepted #{context_label} " \
                     "(typed=#{typed.accepted}, format=#{format_option.accepted}, validator=#{validator.accepted})",
    file: file, line: line

  if text = proof_case.text
    parsed = Amber::Schema::TypeCoercion.parse_uuid?(text)

    if proof_case.expected_accepted
      expected_canonical = proof_case.expected_canonical
      expected_uuid = expected_canonical ? UUID.new(expected_canonical) : nil

      # Plain-word rule 2: every accepted spelling parses to the literal expected UUID and passes all three paths with zero errors.
      parsed.should eq(expected_uuid),
        failure_message: "Rule failed: every accepted spelling parses to the literal expected UUID #{context_label} (got #{parsed.inspect}, expected #{expected_uuid.inspect})",
        file: file, line: line
      typed.accepted.should be_true,
        failure_message: "Rule failed: every accepted spelling passes the typed UUID field #{context_label} (errors=#{typed.error_messages.inspect})",
        file: file, line: line
      typed.error_messages.should be_empty,
        failure_message: "Rule failed: every accepted spelling leaves typed UUID field errors empty #{context_label}",
        file: file, line: line
      typed.normalized_value.should eq(expected_canonical),
        failure_message: "Rule failed: a typed UUID field normalizes every accepted spelling to canonical lowercase hyphenated text #{context_label}",
        file: file, line: line
      format_option.error_messages.should be_empty,
        failure_message: "Rule failed: every accepted spelling leaves format: \"uuid\" errors empty #{context_label}",
        file: file, line: line
      validator.error_messages.should be_empty,
        failure_message: "Rule failed: every accepted spelling leaves Validator::Format errors empty #{context_label}",
        file: file, line: line
      format_option.normalized_value.should eq(text),
        failure_message: "Rule failed: format: \"uuid\" leaves the submitted text as it is #{context_label}",
        file: file, line: line
      validator.normalized_value.should eq(text),
        failure_message: "Rule failed: Validator::Format leaves the submitted text as it is #{context_label}",
        file: file, line: line
    else
      # Plain-word rule 3: every refused spelling is rejected by TypeCoercion.parse_uuid? and fails each path with its exact error class and message.
      parsed.should be_nil,
        failure_message: "Rule failed: every refused spelling is rejected by TypeCoercion.parse_uuid? #{context_label} (got #{parsed.inspect})",
        file: file, line: line
      typed.accepted.should be_false,
        failure_message: "Rule failed: every refused spelling fails the typed UUID field #{context_label}",
        file: file, line: line
      typed.error_classes.should eq(["Amber::Schema::TypeMismatchError"]),
        failure_message: "Rule failed: every refused spelling fails the typed UUID field with TypeMismatchError #{context_label} (got #{typed.error_classes.inspect})",
        file: file, line: line
      typed.error_messages.should eq([TYPED_UUID_ERROR_MESSAGE_2251]),
        failure_message: "Rule failed: every refused spelling fails the typed UUID field with its exact error message #{context_label} (got #{typed.error_messages.inspect})",
        file: file, line: line
      format_option.error_classes.should eq(["Amber::Schema::InvalidFormatError"]),
        failure_message: "Rule failed: every refused spelling fails format: \"uuid\" with InvalidFormatError #{context_label} (got #{format_option.error_classes.inspect})",
        file: file, line: line
      format_option.error_messages.should eq([INVALID_FORMAT_MESSAGE_1955]),
        failure_message: "Rule failed: every refused spelling fails format: \"uuid\" with its exact error message #{context_label} (got #{format_option.error_messages.inspect})",
        file: file, line: line
      validator.error_classes.should eq(["Amber::Schema::InvalidFormatError"]),
        failure_message: "Rule failed: every refused spelling fails Validator::Format with InvalidFormatError #{context_label} (got #{validator.error_classes.inspect})",
        file: file, line: line
      validator.error_messages.should eq([VALIDATOR_MESSAGE_2251]),
        failure_message: "Rule failed: every refused spelling fails Validator::Format with its exact error message #{context_label} (got #{validator.error_messages.inspect})",
        file: file, line: line
    end
  else
    # Plain-word rule 4: a missing or nil optional field raises no UUID error on any of the three paths.
    typed.accepted.should be_true,
      failure_message: "Rule failed: a missing or nil optional field raises no UUID error on the typed UUID field #{context_label}",
      file: file, line: line
    typed.error_messages.should be_empty,
      failure_message: "Rule failed: a missing or nil optional field leaves typed UUID field errors empty #{context_label}",
      file: file, line: line
    format_option.error_messages.should be_empty,
      failure_message: "Rule failed: a missing or nil optional field leaves format: \"uuid\" errors empty #{context_label}",
      file: file, line: line
    validator.error_messages.should be_empty,
      failure_message: "Rule failed: a missing or nil optional field leaves Validator::Format errors empty #{context_label}",
      file: file, line: line
  end
end

describe "shared UUID rule proof walk (#2251)" do
  it "declares the RFC 9562 section 4 and RFC 8141 section 3.1 facts once in UUIDRule" do
    Amber::Schema::TypeCoercion::UUIDRule::Form::Compact.value.should eq 32_u8
    Amber::Schema::TypeCoercion::UUIDRule::Form::Hyphenated.value.should eq 36_u8
    Amber::Schema::TypeCoercion::UUIDRule::Form::Urn.value.should eq 45_u8
    Amber::Schema::TypeCoercion::UUIDRule::URN_PREFIX.should eq "urn:uuid:"
    Amber::Schema::TypeCoercion::UUIDRule::URN_PREFIX_BYTES.should eq 9_u8
    Amber::Schema::TypeCoercion::UUIDRule::HYPHEN_OFFSETS.should eq({8_u8, 13_u8, 18_u8, 23_u8})
    Amber::Schema::TypeCoercion::UUIDRule::HYPHEN_BYTE.should eq '-'.ord.to_u8
    Amber::Schema::TypeCoercion::UUIDRule::DECODED_BYTES.should eq 16_u8
    Amber::Schema::TypeCoercion.parse_uuid?(VALID_HYPHENATED_1955).should eq UUID.new(VALID_HYPHENATED_1955)
  end

  context "at the boundary: every accepted letter case, hex edge and missing value" do
    it "walks all 166 accepted and missing-value cases across all three schema paths" do
      accepted_cases = build_uuid_proof_cases_2251.select(&.expected_accepted)
      accepted_cases.size.to_u16.should eq 166_u16
      accepted_cases.each { |proof_case| check_uuid_proof_step_2251(proof_case) }
    end
  end

  context "just past the boundary: every refused length, hyphen place and wrong character" do
    it "walks all 303 refused cases across all three schema paths" do
      refused_cases = build_uuid_proof_cases_2251.reject(&.expected_accepted)
      refused_cases.size.to_u16.should eq 303_u16
      refused_cases.each { |proof_case| check_uuid_proof_step_2251(proof_case) }
      Amber::Schema::TypeCoercion.parse_uuid?("").should be_nil
    end
  end
end

private class DefaultedUuidSchema2251 < Amber::Schema::Definition
  field :reference, UUID, default: "URN:UUID:#{VALID_HYPHENATED_1955}"
end

private class ListedUuidSchema2251 < Amber::Schema::Definition
  field :reference, UUID, enum: ["Urn:Uuid:550e8400-e29b-41d4-a716-446655440000"]
end

describe "defaults and allowed values of a typed UUID field (#2251)" do
  it "reads a default whose URN prefix is in capital letters" do
    schema = DefaultedUuidSchema2251.new({} of String => JSON::Any)

    schema.validate.errors.should be_empty
    schema.reference.should eq UUID.new(VALID_HYPHENATED_1955)
  end

  it "reads a value and a default before validation" do
    schema = ListedUuidSchema2251.new({"reference" => JSON::Any.new("URN:UUID:#{VALID_HYPHENATED_1955}")})

    schema.reference.should eq UUID.new(VALID_HYPHENATED_1955)
    DefaultedUuidSchema2251.new({} of String => JSON::Any).reference.should eq UUID.new(VALID_HYPHENATED_1955)
  end

  it "accepts every spelling of an allowed value" do
    ACCEPTED_SPELLINGS_2251.each do |text|
      schema = ListedUuidSchema2251.new({"reference" => JSON::Any.new(text)})
      schema.validate.errors.should be_empty, failure_message: text.inspect
    end
  end

  it "refuses a UUID that is one digit away from the allowed value" do
    schema = ListedUuidSchema2251.new({"reference" => JSON::Any.new("550e8400-e29b-41d4-a716-446655440001")})

    schema.validate.errors.map { |error| {error.class.name, error.message.to_s} }.should eq [
      {"Amber::Schema::CustomValidationError", "Value must be one of: Urn:Uuid:550e8400-e29b-41d4-a716-446655440000"},
    ]
  end
end

describe "UUIDs inside a list or a hash (#2251)" do
  it "converts every accepted spelling in a list" do
    submitted = JSON::Any.new(ACCEPTED_SPELLINGS_2251.map { |text| JSON::Any.new(text) })
    converted = JSON::Any.new(ACCEPTED_SPELLINGS_2251.map { JSON::Any.new(VALID_HYPHENATED_1955) })

    Amber::Schema::TypeCoercion.coerce(submitted, "Array(UUID)").should eq converted
  end

  it "reads a single UUID sent as text for a list" do
    all_ones = JSON::Any.new([JSON::Any.new("11111111-1111-1111-1111-111111111111")])
    from_urn = JSON::Any.new([JSON::Any.new(VALID_HYPHENATED_1955)])

    Amber::Schema::TypeCoercion.coerce(JSON::Any.new("1" * 32), "Array(UUID)").should eq all_ones
    Amber::Schema::TypeCoercion.coerce(JSON::Any.new("\"URN:UUID:#{VALID_HYPHENATED_1955}\""), "Array(UUID)").should eq from_urn
  end

  it "converts a hash value whose URN prefix is in capital letters" do
    submitted = JSON::Any.new({"reference" => JSON::Any.new("URN:UUID:#{VALID_HYPHENATED_1955}")})
    converted = JSON::Any.new({"reference" => JSON::Any.new(VALID_HYPHENATED_1955)})

    Amber::Schema::TypeCoercion.coerce(submitted, "Hash(String, UUID)").should eq converted
  end

  it "refuses a list and a hash that hold another URN namespace" do
    refused = JSON::Any.new("URN:GUID:#{VALID_HYPHENATED_1955}")

    Amber::Schema::TypeCoercion.coerce(JSON::Any.new([refused]), "Array(UUID)").should be_nil
    Amber::Schema::TypeCoercion.coerce(JSON::Any.new({"reference" => refused}), "Hash(String, UUID)").should be_nil
  end

  it "answers can_coerce? by the same rule" do
    Amber::Schema::TypeCoercion.can_coerce?(JSON::Any.new("URN:UUID:#{VALID_HYPHENATED_1955}"), "UUID").should be_true
    Amber::Schema::TypeCoercion.can_coerce?(JSON::Any.new("URN:GUID:#{VALID_HYPHENATED_1955}"), "UUID").should be_false
  end
end
