require "../../src/amber"

# One field key per build: the printable edges, or the character on either
# side of them.
struct CBORKeyCharacterRecord
  include Amber::Schema::CBOR::Serializable

  {% if flag?(:unit_separator_cbor_key) %}
    @[Amber::Schema::CBOR::Field(key: "a\u{1F}b")]
  {% elsif flag?(:delete_cbor_key) %}
    @[Amber::Schema::CBOR::Field(key: "a\u{7F}b")]
  {% else %}
    @[Amber::Schema::CBOR::Field(key: " ~")]
  {% end %}
  getter value : UInt8 = 1_u8

  def initialize
  end
end

CBORKeyCharacterRecord.new.to_cbor
