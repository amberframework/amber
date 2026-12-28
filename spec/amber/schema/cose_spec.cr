require "../../spec_helper"

# Build the envelope from the original protected bytes so a non-minimal
# algorithm encoding is authenticated as received, as RFC 9052 requires.
private def envelope_with_headers(protected_bytes : Bytes, labels : Array(UInt8), message : Amber::Schema::COSE::Encrypt0Message, sealed : Bytes) : Bytes
  io = IO::Memory.new
  io.write(Bytes[0xd0, 0x83])
  Amber::Schema::CBOR.write_bytes(io, protected_bytes)
  Amber::Schema::CBOR.write_head(io, 5_u8, labels.size.to_u64)
  labels.each do |label|
    io.write_byte(label)
    if label == 5
      Amber::Schema::CBOR.write_bytes(io, message.nonce.to_slice)
    else
      Amber::Schema::CBOR.write_bytes(io, message.key_id.to_slice)
    end
  end
  Amber::Schema::CBOR.write_bytes(io, sealed)
  io.to_slice
end

# Seals *plaintext* with *header* as the protected bytes of the
# Enc_structure, so the tag authenticates that exact header and only
# header validation can refuse the envelope.
private def seal_under_header(header : Bytes, message : Amber::Schema::COSE::Encrypt0Message, local_provider : Amber::Schema::COSE::KeyProvider, plaintext : Bytes) : Bytes
  aad = IO::Memory.new
  aad.write_byte(0x83_u8)
  Amber::Schema::CBOR.write_text(aad, "Encrypt0")
  Amber::Schema::CBOR.write_bytes(aad, header)
  Amber::Schema::CBOR.write_bytes(aad, Bytes.empty)
  Amber::Schema::COSE::ChaCha20Poly1305.seal(local_provider.current_key, message.nonce.to_slice, plaintext, aad.to_slice)
end

private def expect_invalid_encrypt0(wire : Bytes, local_provider : Amber::Schema::COSE::KeyProvider) : Nil
  error = expect_raises(Amber::Schema::COSE::Error) do
    Amber::Schema::COSE.decrypt0(IO::Memory.new(wire), local_provider)
  end
  error.message.should eq("Encrypted request authentication failed")
  error.code.should eq("invalid_cose")
  error.http_status.should eq(400)
end

describe "Amber::Schema::COSE Encrypt0 ciphertext element (RFC 9052 section 5.2)" do
  it "opens a byte string and refuses nil or a text string in its place" do
    local_provider = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 7_u8), "k")
    message = Amber::Schema::COSE.seal0(Bytes.empty, local_provider)
    wire = message.to_bytes
    Amber::Schema::COSE.decrypt0(IO::Memory.new(wire), local_provider).should eq(Bytes.empty)

    # The last 17 bytes are the ciphertext element: 0x50 and its 16 bytes.
    head = wire[0, wire.size - 17]
    wire[head.size].should eq(0x50_u8)
    expect_invalid_encrypt0(head + Bytes[0xf6], local_provider)
    # 0x70 starts a text string of the same length.
    expect_invalid_encrypt0(head + Bytes[0x70] + Bytes.new(16, 0x61_u8), local_provider)
  end
end

describe "Amber::Schema::COSE Encrypt0 envelope limits (RFC 9052)" do
  context "at the boundary: RFC 9052 sections 3, 3.1 and 5.2" do
    # The same 42-byte message as "opens an empty message with a 32-byte key,
    # 12-byte IV and 16-byte tag" below: this example pins the RFC 9052
    # framing and header labels, that one the RFC 9053 field sizes.
    it "opens the tagged three-element empty message with either unprotected map order" do
      local_provider = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 3_u8), "k")
      message = Amber::Schema::COSE.seal0(Bytes.empty, local_provider)
      header = message.protected_bytes
      header.should eq(Bytes[0xa1, 1, 0x18, 0x18])
      message.ciphertext.size.should eq(16)
      wire = message.to_bytes
      wire[0, 2].should eq(Bytes[0xd0, 0x83])
      wire.size.should eq(42)
      Amber::Schema::COSE.decrypt0(IO::Memory.new(wire), local_provider).should eq(Bytes.empty)
      reversed = envelope_with_headers(header, [5_u8, 4_u8], message, message.ciphertext)
      Amber::Schema::COSE.decrypt0(IO::Memory.new(reversed), local_provider).should eq(Bytes.empty)
    end

    it "authenticates the original 9-byte heads for the protected algorithm map" do
      local_provider = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 4_u8), "k")
      # Use a fixed nonce for this single known input and fixture key.
      message = Amber::Schema::COSE::Encrypt0Message.new("k", StaticArray(UInt8, 12).new(2_u8), Bytes.empty)
      header = Bytes[0xbb, 0, 0, 0, 0, 0, 0, 0, 1, 0x1b, 0, 0, 0, 0, 0, 0, 0, 1, 0x1b, 0, 0, 0, 0, 0, 0, 0, 24]
      header.size.should eq(27)
      sealed = seal_under_header(header, message, local_provider, "x".to_slice)
      wire = envelope_with_headers(header, [4_u8, 5_u8], message, sealed)
      Amber::Schema::COSE.decrypt0(IO::Memory.new(wire), local_provider).should eq("x".to_slice)
      expect_invalid_encrypt0(envelope_with_headers(message.protected_bytes, [4_u8, 5_u8], message, sealed), local_provider)
    end

    # `open_into` reads the protected header into a 16-byte stack buffer and
    # a longer one into its own heap buffer. Both sides of that switch hold a
    # legal `{1: 24}` (map head 9 bytes, key 5 bytes, value 2 or 3 bytes),
    # each sealed under its own header bytes.
    it "opens a 16-byte encoding of {1: 24}, which fills the stack buffer" do
      local_provider = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 6_u8), "k")
      message = Amber::Schema::COSE::Encrypt0Message.new("k", StaticArray(UInt8, 12).new(4_u8), Bytes.empty)
      header16 = Bytes[0xbb, 0, 0, 0, 0, 0, 0, 0, 1, 0x1a, 0, 0, 0, 1, 0x18, 24]
      header16.size.should eq(16)
      sealed16 = seal_under_header(header16, message, local_provider, "sixteen".to_slice)
      wire16 = envelope_with_headers(header16, [4_u8, 5_u8], message, sealed16)
      Amber::Schema::COSE.decrypt0(IO::Memory.new(wire16), local_provider).should eq("sixteen".to_slice)
      # The tag authenticates these header bytes only.
      expect_invalid_encrypt0(envelope_with_headers(message.protected_bytes, [4_u8, 5_u8], message, sealed16), local_provider)
      # The 16-byte header carrying the 17-byte header's seal is refused.
      header17 = Bytes[0xbb, 0, 0, 0, 0, 0, 0, 0, 1, 0x1a, 0, 0, 0, 1, 0x19, 0, 24]
      sealed17 = seal_under_header(header17, message, local_provider, "seventeen".to_slice)
      expect_invalid_encrypt0(envelope_with_headers(header16, [4_u8, 5_u8], message, sealed17), local_provider)
    end

    it "opens a 17-byte encoding of {1: 24}, the first read into its own buffer" do
      local_provider = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 6_u8), "k")
      message = Amber::Schema::COSE::Encrypt0Message.new("k", StaticArray(UInt8, 12).new(4_u8), Bytes.empty)
      header17 = Bytes[0xbb, 0, 0, 0, 0, 0, 0, 0, 1, 0x1a, 0, 0, 0, 1, 0x19, 0, 24]
      header17.size.should eq(17)
      sealed17 = seal_under_header(header17, message, local_provider, "seventeen".to_slice)
      wire17 = envelope_with_headers(header17, [4_u8, 5_u8], message, sealed17)
      Amber::Schema::COSE.decrypt0(IO::Memory.new(wire17), local_provider).should eq("seventeen".to_slice)
      # The tag authenticates these header bytes only.
      expect_invalid_encrypt0(envelope_with_headers(message.protected_bytes, [4_u8, 5_u8], message, sealed17), local_provider)
      # The 17-byte header carrying the 16-byte header's seal is refused.
      header16 = Bytes[0xbb, 0, 0, 0, 0, 0, 0, 0, 1, 0x1a, 0, 0, 0, 1, 0x18, 24]
      sealed16 = seal_under_header(header16, message, local_provider, "sixteen".to_slice)
      expect_invalid_encrypt0(envelope_with_headers(header17, [4_u8, 5_u8], message, sealed16), local_provider)
    end

    it "retains the 64-byte ID and its message across the 65th byte and a key addition" do
      first = "a" * 64
      second = first + "b"
      local_provider = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 1_u8), first)
      # The same key bytes under the longer ID: only the ID lookup can refuse.
      other = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 1_u8), second)
      before = Amber::Schema::COSE.encrypt0("a".to_slice, local_provider)
      after = Amber::Schema::COSE.encrypt0("b".to_slice, other)
      before.size.should eq(107)
      after.size.should eq(108)
      Amber::Schema::COSE.decrypt0(IO::Memory.new(before), local_provider).should eq("a".to_slice)
      expect_invalid_encrypt0(after, local_provider)
      local_provider.add(second, other.current_key)
      Amber::Schema::COSE.decrypt0(IO::Memory.new(after), local_provider).should eq("b".to_slice)
      Amber::Schema::COSE.decrypt0(IO::Memory.new(before), local_provider).should eq("a".to_slice)
    end
  end

  context "just past the boundary: incomplete or ambiguous Encrypt0 headers" do
    it "refuses an empty key ID before sealing" do
      error = expect_raises(ArgumentError) { Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 4_u8), "") }
      error.message.should eq("COSE key id cannot be empty")
    end

    it "rejects missing, duplicate and extra labels" do
      local_provider = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 4_u8), "k")
      message = Amber::Schema::COSE.seal0(Bytes.empty, local_provider)
      {[4_u8], [5_u8], [4_u8, 5_u8, 4_u8], [4_u8, 5_u8, 6_u8]}.each do |labels|
        expect_invalid_encrypt0(envelope_with_headers(message.protected_bytes, labels, message, message.ciphertext), local_provider)
      end
    end

    it "refuses empty, 28-byte and 257-byte protected headers that the tag authenticates" do
      local_provider = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 4_u8), "k")
      message = Amber::Schema::COSE::Encrypt0Message.new("k", StaticArray(UInt8, 12).new(3_u8), Bytes.empty)
      # The longest legal `{1: 24}` uses three 9-byte heads.
      widest = Bytes[0xbb, 0, 0, 0, 0, 0, 0, 0, 1, 0x1b, 0, 0, 0, 0, 0, 0, 0, 1, 0x1b, 0, 0, 0, 0, 0, 0, 0, 24]
      widest.size.should eq(27)
      # Control: the 27-byte header sealed the same way opens.
      wire = envelope_with_headers(widest, [4_u8, 5_u8], message, seal_under_header(widest, message, local_provider, "x".to_slice))
      Amber::Schema::COSE.decrypt0(IO::Memory.new(wire), local_provider).should eq("x".to_slice)
      over = Bytes.new(28, 0_u8)
      over.copy_from(widest)
      longest = Bytes.new(257, 0_u8)
      longest.copy_from(widest)
      {Bytes.empty, over, longest}.each do |header|
        sealed = seal_under_header(header, message, local_provider, "x".to_slice)
        expect_invalid_encrypt0(envelope_with_headers(header, [4_u8, 5_u8], message, sealed), local_provider)
      end
    end

    it "rejects an absent body, an untagged array, tag 17, and arrays of two or four" do
      local_provider = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 5_u8), "k")
      wire = Amber::Schema::COSE.encrypt0(Bytes.empty, local_provider)
      expect_invalid_encrypt0(Bytes.empty, local_provider)
      expect_invalid_encrypt0(wire[1..], local_provider)
      { {0xd1_u8, 0x83_u8}, {0xd0_u8, 0x82_u8}, {0xd0_u8, 0x84_u8} }.each do |tag, array|
        malformed = wire.dup
        malformed[0] = tag
        malformed[1] = array
        expect_invalid_encrypt0(malformed, local_provider)
      end
      Amber::Schema::COSE.decrypt0(IO::Memory.new(wire), local_provider).should eq(Bytes.empty)
    end
  end
end

describe Amber::Schema::COSE do
  key = Bytes.new(32) { |index| (index + 1).to_u8 }
  provider = Amber::Schema::COSE::KeyProvider.new(key, "primary")
  data = {
    "name"  => JSON::Any.new("Amber"),
    "count" => JSON::Any.new(2_i64),
  }

  it "round-trips authenticated CBOR in a tagged COSE Encrypt0 message" do
    plaintext = Amber::Schema::CBOR.encode(data)
    encrypted = Amber::Schema::COSE.encrypt0(plaintext, provider)
    encrypted[0].should eq(0xd0_u8)

    opened = Amber::Schema::COSE.decrypt0(IO::Memory.new(encrypted), provider)
    Amber::Schema::CBOR.decode_object(IO::Memory.new(opened)).should eq(data)
  end

  context "at the boundary: RFC 9053 section 4.3 key, nonce and ciphertext sizes" do
    # The same 42-byte message as "opens the tagged three-element empty message
    # with either unprotected map order" above, which pins the RFC 9052
    # framing and header labels; this example pins the RFC 9053 field sizes.
    it "opens an empty message with a 32-byte key, 12-byte IV and 16-byte tag" do
      local_provider = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 7_u8), "k")
      local_provider.current_key.size.should eq(32)
      message = Amber::Schema::COSE.seal0(Bytes.empty, local_provider)
      message.nonce.to_slice.size.should eq(12)
      message.ciphertext.size.should eq(16)
      wire = message.to_bytes
      wire.size.should eq(42)
      message.encoded_size.should eq(wire.size)
      Amber::Schema::COSE.decrypt0(IO::Memory.new(wire), local_provider).should eq(Bytes.empty)
    end

    it "preserves the last stack-sized message across the first larger ciphertext" do
      local_provider = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 7_u8), "k")
      # A one-entry map with an empty key and a two-byte text length
      # has five bytes of overhead. Exercise the stack path in decrypt_object.
      first = {"" => JSON::Any.new("a" * 1019)}
      second = {"" => JSON::Any.new("b" * 1020)}
      prior = Amber::Schema::COSE.seal_object(first, local_provider)
      prior.ciphertext.size.should eq(1040)
      wire = prior.to_bytes
      wire.size.should eq(1068)
      opened = Amber::Schema::COSE.decrypt_object(IO::Memory.new(wire), local_provider)
      opened.should eq(first)

      larger = Amber::Schema::COSE.seal_object(second, local_provider)
      larger.ciphertext.size.should eq(1041)
      larger.encoded_size.should eq(1069)
      Amber::Schema::COSE.decrypt_object(IO::Memory.new(larger.to_bytes), local_provider).should eq(second)
      opened.should eq(first)
      Amber::Schema::COSE.decrypt_object(IO::Memory.new(wire), local_provider).should eq(first)
    end
  end

  context "just past the boundary: missing or off-size RFC 9053 section 4.3 inputs" do
    it "rejects each illegal key size before replacing the active key" do
      local_provider = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 7_u8), "k")
      {0_u8, 31_u8, 33_u8}.each do |count|
        error = expect_raises(ArgumentError) { Amber::Schema::COSE::KeyProvider.new(Bytes.new(count, 0_u8), "k") }
        error.message.should eq("COSE key must be 32 bytes")
        error = expect_raises(ArgumentError) { local_provider.add("k", Bytes.new(count, 0_u8)) }
        error.message.should eq("COSE key must be 32 bytes")
        local_provider.current_key.should eq(Bytes.new(32, 7_u8))
      end
    end

    it "refuses an empty, 11-byte or 13-byte IV and an empty or 15-byte tag" do
      local_provider = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 7_u8), "k")
      message = Amber::Schema::COSE.seal0(Bytes.empty, local_provider)
      wire = message.to_bytes
      wire[12].should eq(0x4c_u8)
      { {0_u8, 16_u8}, {11_u8, 16_u8}, {13_u8, 16_u8}, {12_u8, 0_u8}, {12_u8, 15_u8} }.each do |iv_size, tag_size|
        # Keep the CBOR framing valid and change one field length at a time.
        malformed = IO::Memory.new
        malformed.write(wire[0, 12])
        iv = Bytes.new(iv_size, 0_u8)
        if iv_size == 12
          wire[13, 12].copy_to(iv)
        end
        Amber::Schema::CBOR.write_bytes(malformed, iv)
        Amber::Schema::CBOR.write_bytes(malformed, message.ciphertext[0, tag_size])
        error = expect_raises(Amber::Schema::COSE::Error) do
          Amber::Schema::COSE.decrypt0(IO::Memory.new(malformed.to_slice), local_provider)
        end
        error.message.should eq("Encrypted request authentication failed")
        error.http_status.should eq(400)
        error.code.should eq("invalid_cose")
      end
      Amber::Schema::COSE.decrypt0(IO::Memory.new(wire), local_provider).should eq(Bytes.empty)
    end
  end

  it "uses a fresh nonce for every message" do
    plaintext = Amber::Schema::CBOR.encode(data)
    Amber::Schema::COSE.encrypt0(plaintext, provider).should_not eq(
      Amber::Schema::COSE.encrypt0(plaintext, provider)
    )
  end

  it "rejects ciphertext tampering without exposing a crypto oracle" do
    encrypted = Amber::Schema::COSE.encrypt0(Amber::Schema::CBOR.encode(data), provider)
    encrypted[encrypted.size - 1] ^= 1_u8
    expect_raises(Amber::Schema::COSE::Error, "Encrypted request authentication failed") do
      Amber::Schema::COSE.decrypt0(IO::Memory.new(encrypted), provider)
    end
  end

  it "supports key rotation by key id" do
    old_key = Bytes.new(32, 9_u8)
    old_provider = Amber::Schema::COSE::KeyProvider.new(old_key, "old")
    encrypted = Amber::Schema::COSE.encrypt0(Amber::Schema::CBOR.encode(data), old_provider)

    rotated = Amber::Schema::COSE::KeyProvider.new(key, "new").add("old", old_key)
    Amber::Schema::COSE.decrypt0(IO::Memory.new(encrypted), rotated).should_not be_empty
  end

  it "isolates nonce and cipher state across concurrent messages" do
    channel = Channel(Tuple(Bytes, Bytes)).new
    payload = Amber::Schema::CBOR.encode(data)

    50.times do
      spawn do
        encrypted = Amber::Schema::COSE.encrypt0(payload, provider)
        opened = Amber::Schema::COSE.decrypt0(IO::Memory.new(encrypted), provider)
        channel.send({encrypted, opened})
      end
    end

    ciphertexts = Set(String).new
    50.times do
      encrypted, opened = channel.receive
      decoded = Amber::Schema::CBOR.decode_object(IO::Memory.new(opened))
      decoded.should eq(data)
      ciphertexts << encrypted.hexstring
    end
    ciphertexts.size.should eq(50)
  end
end

describe Amber::Schema::COSE::ChaCha20Poly1305 do
  it "reproduces the RFC 8439 section 2.8.2 vector" do
    key = "808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f".hexbytes
    nonce = "070000004041424344454647".hexbytes
    aad = "50515253c0c1c2c3c4c5c6c7".hexbytes
    plaintext = "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.".to_slice
    expected = "d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d6" \
               "3dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b36" \
               "92ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc" \
               "3ff4def08e4b7a9de576d26586cec64b61161ae10b594f09e26a7e902ecbd0600691"

    sealed = Amber::Schema::COSE::ChaCha20Poly1305.seal(key, nonce, plaintext, aad)
    sealed.hexstring.should eq(expected)
    Amber::Schema::COSE::ChaCha20Poly1305.open(key, nonce, sealed, aad).should eq(plaintext)
  end
end

describe "Amber::Schema::COSE wire compatibility and stack buffers" do
  vector_provider = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32) { |index| (index * 7 + 1).to_u8 }, "vector-2026-12")
  # Sealed by upstream v2-dev at f3504ad4 (before AC7), one short and one
  # longer than the 1 KiB stack plaintext.
  list_of_vectors = File.read_lines(File.join(__DIR__, "../../fixtures/cose/encrypt0_from_v2_dev.txt")).map(&.hexbytes)

  it "opens messages the earlier encoder sealed, through decrypt0 and decrypt_object" do
    short_message, long_message = list_of_vectors
    expected_short = {"note" => JSON::Any.new("sealed by v2-dev"), "count" => JSON::Any.new(3_i64)}
    Amber::Schema::CBOR.decode_object(Amber::Schema::COSE.decrypt0(IO::Memory.new(short_message), vector_provider)).should eq(expected_short)
    Amber::Schema::COSE.decrypt_object(IO::Memory.new(short_message), vector_provider).should eq(expected_short)
    Amber::Schema::COSE.decrypt_object(IO::Memory.new(long_message), vector_provider)["note"].as_s.should eq("x" * 1500)
  end

  it "writes the earlier encoder's bytes exactly from the same nonce and ciphertext" do
    list_of_vectors.each do |message|
      # The v2-dev layout: d0 83 44 a1011818 a2 04 4e <key id> 05 4c <nonce> 58|59 <len> <ciphertext>
      nonce = StaticArray(UInt8, 12).new { |index| message[26 + index] }
      ciphertext_start = message[38] == 0x58 ? 40 : 41
      rebuilt = Amber::Schema::COSE::Encrypt0Message.new("vector-2026-12", nonce, message[ciphertext_start..])
      rebuilt.to_bytes.should eq(message)
      rebuilt.encoded_size.should eq(message.size)
    end
  end

  it "rejects a tampered message through decrypt_object" do
    tampered = list_of_vectors[1].dup
    tampered[tampered.size - 20] ^= 1_u8
    expect_raises(Amber::Schema::COSE::Error, "Encrypted request authentication failed") do
      Amber::Schema::COSE.decrypt_object(IO::Memory.new(tampered), vector_provider)
    end
  end

  it "seals short and long objects that open to the same data" do
    short = {"note" => JSON::Any.new("short")}
    long = {"note" => JSON::Any.new("y" * 2000)}
    [short, long].each do |data|
      sealed = Amber::Schema::COSE.seal_object(data, vector_provider).to_bytes
      Amber::Schema::COSE.decrypt_object(IO::Memory.new(sealed), vector_provider).should eq(data)
    end
  end
end

private def nonce_through_a_helper(message : Amber::Schema::COSE::Encrypt0Message) : StaticArray(UInt8, 12)
  message.nonce
end

# True when *part* occurs inside *bytes*.
private def bytes_include?(bytes : Bytes, part : Bytes) : Bool
  (0..bytes.size - part.size).any? { |start| bytes[start, part.size] == part }
end

# Seals *plaintext* in an Encrypt0 envelope whose protected header is
# *protected_bytes* exactly, authenticated as written.
private def seal_with_protected_header(protected_bytes : Bytes, plaintext : Bytes, key : Bytes, key_id : String) : Bytes
  nonce = Bytes.new(12) { |index| (index + 40).to_u8 }
  structure = IO::Memory.new
  Amber::Schema::CBOR.write_head(structure, 4_u8, 3_u64)
  Amber::Schema::CBOR.write_text(structure, "Encrypt0")
  Amber::Schema::CBOR.write_bytes(structure, protected_bytes)
  Amber::Schema::CBOR.write_bytes(structure, Bytes.empty)
  ciphertext = Amber::Schema::COSE::ChaCha20Poly1305.seal(key, nonce, plaintext, structure.to_slice)
  message = IO::Memory.new
  Amber::Schema::CBOR.write_head(message, 6_u8, 16_u64)
  Amber::Schema::CBOR.write_head(message, 4_u8, 3_u64)
  Amber::Schema::CBOR.write_bytes(message, protected_bytes)
  Amber::Schema::CBOR.write_head(message, 5_u8, 2_u64)
  Amber::Schema::CBOR.write_int(message, 4_i64)
  Amber::Schema::CBOR.write_bytes(message, key_id.to_slice)
  Amber::Schema::CBOR.write_int(message, 5_i64)
  Amber::Schema::CBOR.write_bytes(message, nonce)
  Amber::Schema::CBOR.write_bytes(message, ciphertext)
  message.to_slice
end

describe "Amber::Schema::COSE protected headers" do
  key = Bytes.new(32) { |index| (index * 3 + 5).to_u8 }
  provider = Amber::Schema::COSE::KeyProvider.new(key, "header-check")
  data = {"note" => JSON::Any.new("long form header")}
  plaintext = Amber::Schema::CBOR.encode(data)

  it "opens authentic messages whose protected header is a longer valid encoding of {1: 24}" do
    [Bytes[0xb8, 0x01, 0x01, 0x18, 0x18], Bytes[0xa1, 0x18, 0x01, 0x18, 0x18], Bytes[0xa1, 0x01, 0x19, 0x00, 0x18]].each do |protected_bytes|
      message = seal_with_protected_header(protected_bytes, plaintext, key, "header-check")
      Amber::Schema::COSE.decrypt_object(IO::Memory.new(message), provider).should eq(data)
      Amber::Schema::CBOR.decode_object(Amber::Schema::COSE.decrypt0(IO::Memory.new(message), provider)).should eq(data)
    end
  end

  it "rejects a protected header naming another algorithm or carrying more" do
    [Bytes[0xa1, 0x01, 0x03], Bytes[0xa2, 0x01, 0x18, 0x18, 0x04, 0x41, 0x00], Bytes[0xa1, 0x01, 0x18, 0x18, 0x00]].each do |protected_bytes|
      message = seal_with_protected_header(protected_bytes, plaintext, key, "header-check")
      expect_raises(Amber::Schema::COSE::Error, "Encrypted request authentication failed") { Amber::Schema::COSE.decrypt_object(IO::Memory.new(message), provider) }
    end
  end

  it "hands back a nonce that outlives the message value" do
    sealed = Amber::Schema::COSE.seal0(plaintext, provider)
    nonce = nonce_through_a_helper(sealed)
    Amber::Schema::COSE.seal0(plaintext, provider) # another call reuses the stack
    bytes_include?(sealed.to_bytes, nonce.to_slice).should be_true
  end
end

describe "Amber::Schema::COSE unprotected header labels (RFC 9052 section 3)" do
  # Every repeated label carries the same valid value, so the tag still
  # matches and only the label check can refuse the message.
  it "opens kid (4) and IV (5) once in either order, and refuses each repeated, missing or extra label" do
    local_provider = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 4_u8), "k")
    message = Amber::Schema::COSE.seal0("x".to_slice, local_provider)
    header = message.protected_bytes

    {[4_u8, 5_u8], [5_u8, 4_u8]}.each do |labels|
      wire = envelope_with_headers(header, labels, message, message.ciphertext)
      Amber::Schema::COSE.decrypt0(IO::Memory.new(wire), local_provider).should eq("x".to_slice)
    end

    {[4_u8, 5_u8, 5_u8], [5_u8, 4_u8, 5_u8], [5_u8, 5_u8, 4_u8]}.each do |labels|
      expect_invalid_encrypt0(envelope_with_headers(header, labels, message, message.ciphertext), local_provider)
    end

    {[4_u8, 5_u8, 4_u8], [4_u8], [5_u8], [] of UInt8, [4_u8, 5_u8, 6_u8]}.each do |labels|
      expect_invalid_encrypt0(envelope_with_headers(header, labels, message, message.ciphertext), local_provider)
    end

    Amber::Schema::COSE.decrypt0(IO::Memory.new(message.to_bytes), local_provider).should eq("x".to_slice)
  end
end
