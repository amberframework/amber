require "base64"
require "random/secure"
require "beryl/crypto"

module Amber::Schema::COSE
  extend self

  CONTENT_TYPE          = "application/cose"
  TAG_ENCRYPT0          = 16_i64
  ALG_CHACHA20_POLY1305 = 24_i64
  HEADER_ALGORITHM      =  1_i64
  HEADER_KEY_ID         =  4_i64
  HEADER_IV             =  5_i64
  KEY_SIZE              =     32
  NONCE_SIZE            =     12
  TAG_SIZE              =     16
  private ENCRYPT0_CONTEXT      = "Encrypt0"

  class Error < RequestParseError
    def initialize(message = "Encrypted request authentication failed", code = "invalid_cose")
      super(message, code)
    end
  end

  # Raised when a `KeyProvider` fails to look up a key, for example because
  # the key service it asks is down. It is the server's fault, never the
  # client's, so it is answered with 500 on every path, also when a registered
  # body parser meets it (decision record 0047).
  class KeyProviderError < Exception
  end

  # A process-wide provider contains immutable key material and supports an old
  # key grace window during rotation. A fresh nonce and cipher context are still
  # created for every message.
  class KeyProvider
    getter key_id : String

    @keys = {} of String => Bytes
    @rotation_lock = Mutex.new

    def initialize(key : Bytes, @key_id : String)
      add(@key_id, key)
    end

    def current_key : Bytes
      @keys[@key_id]
    end

    def add(key_id : String, key : Bytes) : self
      raise ArgumentError.new("COSE key must be #{KEY_SIZE} bytes") unless key.size == KEY_SIZE
      raise ArgumentError.new("COSE key id cannot be empty") if key_id.empty?
      # Publish a new immutable snapshot so active requests never observe a
      # Hash being mutated during key rotation. Reads stay lock-free.
      @rotation_lock.synchronize do
        keys = @keys.dup
        keys[key_id] = key.dup
        @keys = keys
      end
      self
    end

    # The key named by *key_id*, matched byte for byte without building a
    # String; a provider holds one key and its grace keys, so this is short.
    def resolve(key_id : Bytes) : Bytes?
      @keys.each do |known_key_id, key|
        return key if known_key_id.to_slice == key_id
      end
      nil
    end

    # There is intentionally no development fallback key. Applications must
    # make encryption an explicit configuration decision.
    def self.from_env!(key_variable = "AMBER_WIRE_KEY", key_id_variable = "AMBER_WIRE_KEY_ID") : self
      encoded = ENV[key_variable]? || raise ArgumentError.new("#{key_variable} is required for COSE")
      key_id = ENV[key_id_variable]? || raise ArgumentError.new("#{key_id_variable} is required for COSE")
      new(Base64.decode(encoded), key_id)
    end
  end

  module Configuration
    class_property key_provider : KeyProvider? = nil
  end

  def configure(provider : KeyProvider) : Nil
    Configuration.key_provider = provider
  end

  def key_provider : KeyProvider?
    Configuration.key_provider
  end

  # The protected header every message carries, `{1: 24}` (algorithm
  # ChaCha20-Poly1305), already encoded.
  private PROTECTED_HEADER = StaticArray[0xa1_u8, 0x01_u8, 0x18_u8, 0x18_u8]

  # The Enc_structure fits this many stack bytes when the protected header
  # and the external AAD are short, as Amber's own messages are.
  private ENCRYPTION_STRUCTURE_BYTES = 48

  # The largest plaintext `decrypt_object` and `seal_object` keep on the
  # stack.
  private STACK_PLAINTEXT_BYTES  = 1024
  private STACK_CIPHERTEXT_BYTES = 1040 # STACK_PLAINTEXT_BYTES + TAG_SIZE

  # One sealed COSE_Encrypt0 message, ready to write. Its size is known
  # before it is written, so a response can send its Content-Length and
  # write the message straight to the socket. The nonce lives in the
  # message itself; the ciphertext (with its tag) is its one buffer.
  struct Encrypt0Message
    getter key_id : String
    getter ciphertext : Bytes
    @nonce : StaticArray(UInt8, 12)

    def initialize(@key_id : String, @nonce : StaticArray(UInt8, 12), @ciphertext : Bytes)
    end

    # The protected header, `{1: 24}`, as written (read-only).
    def protected_bytes : Bytes
      Slice.new(PROTECTED_HEADER.to_unsafe, PROTECTED_HEADER.size, read_only: true)
    end

    # A copy of the nonce, so it outlives this message value.
    def nonce : StaticArray(UInt8, 12)
      @nonce
    end

    # The number of bytes `write` writes.
    def encoded_size : Int32
      CBOR.head_size(TAG_ENCRYPT0.to_u64) + 1 +
        bytes_size(PROTECTED_HEADER.size) + 1 +
        CBOR.head_size(HEADER_KEY_ID.to_u64) + bytes_size(key_id.bytesize) +
        CBOR.head_size(HEADER_IV.to_u64) + bytes_size(NONCE_SIZE) +
        bytes_size(ciphertext.size)
    end

    # Writes the tagged COSE_Encrypt0 message to *io*.
    def write(io : IO) : Nil
      CBOR.write_head(io, 6_u8, TAG_ENCRYPT0.to_u64)
      CBOR.write_head(io, 4_u8, 3_u64)
      CBOR.write_bytes(io, protected_bytes)
      CBOR.write_head(io, 5_u8, 2_u64)
      CBOR.write_int(io, HEADER_KEY_ID)
      CBOR.write_bytes(io, key_id.to_slice)
      CBOR.write_int(io, HEADER_IV)
      CBOR.write_bytes(io, @nonce.to_slice)
      CBOR.write_bytes(io, ciphertext)
    end

    # The message in a buffer of exactly `encoded_size` bytes.
    def to_bytes : Bytes
      bytes = Bytes.new(encoded_size)
      write(CBOR::ByteWriter.new(bytes))
      bytes
    end

    private def bytes_size(size : Int32) : Int32
      CBOR.head_size(size.to_u64) + size
    end
  end

  # Seals *plaintext* with a fresh nonce under the provider's current key.
  def seal0(plaintext : Bytes, provider : KeyProvider, external_aad : Bytes = Bytes.empty) : Encrypt0Message
    nonce = StaticArray(UInt8, 12).new(0_u8)
    Random::Secure.random_bytes(nonce.to_slice)
    ciphertext = Bytes.new(plaintext.size + TAG_SIZE)
    with_encryption_structure(PROTECTED_HEADER.to_slice, external_aad) do |associated_data|
      ChaCha20Poly1305.seal_into(provider.current_key, nonce.to_slice, plaintext, associated_data, ciphertext)
    end
    Encrypt0Message.new(provider.key_id, nonce, ciphertext)
  end

  def encrypt0(plaintext : Bytes, provider : KeyProvider, external_aad : Bytes = Bytes.empty) : Bytes
    seal0(plaintext, provider, external_aad).to_bytes
  end

  # Decrypts a COSE_Encrypt0 message from *io*. With
  # *max_document_body_bytes*, a longer message raises
  # `Amber::Exceptions::ParameterLimitExceeded` before any declared length
  # is allocated. The protected header, key id and nonce are read into the
  # stack; only the ciphertext and the plaintext are allocated.
  def decrypt0(io : IO, provider : KeyProvider, external_aad : Bytes = Bytes.empty, max_document_body_bytes : UInt32? = nil) : Bytes
    open_into(io, provider, external_aad, max_document_body_bytes, Bytes.empty)
  end

  # Decrypts a COSE_Encrypt0 message from *io* and decodes its CBOR map, as
  # `CBOR.decode_object(decrypt0(io, provider))` does. A plaintext of up to
  # 1 KiB is opened on the stack and wiped once it is decoded, so a small
  # message allocates no plaintext buffer.
  def decrypt_object(io : IO, provider : KeyProvider, max_document_body_bytes : UInt32? = nil) : Hash(String, JSON::Any)
    storage = StaticArray(UInt8, STACK_PLAINTEXT_BYTES).new(0_u8)
    plaintext = open_into(io, provider, Bytes.empty, max_document_body_bytes, storage.to_slice)
    begin
      CBOR.decode_object(plaintext)
    ensure
      ::Beryl::Crypto::SecretWiping.wipe(plaintext)
    end
  end

  # Seals the CBOR of *data* for a response. A plaintext of up to 1 KiB is
  # encoded on the stack and wiped once it is sealed.
  def seal_object(data : Hash(String, JSON::Any), provider : KeyProvider) : Encrypt0Message
    value = JSON::Any.new(data)
    size = CBOR.encoded_size(value)
    return seal0(CBOR.encode(data), provider) if size > STACK_PLAINTEXT_BYTES

    storage = StaticArray(UInt8, STACK_PLAINTEXT_BYTES).new(0_u8)
    plaintext = storage.to_slice[0, size]
    begin
      CBOR.write_json(CBOR::ByteWriter.new(plaintext), value)
      seal0(plaintext, provider)
    ensure
      ::Beryl::Crypto::SecretWiping.wipe(plaintext)
    end
  end

  # Reads and authenticates one message, then opens it into the front of
  # *storage* when it fits there, or into a new buffer when it does not.
  private def open_into(io : IO, provider : KeyProvider, external_aad : Bytes, max_document_body_bytes : UInt32?, storage : Bytes) : Bytes
    has_read_the_message = false
    reader = CBOR::Reader.new(io, document_limit: max_document_body_bytes)
    raise Error.new unless reader.read_tag == TAG_ENCRYPT0
    raise Error.new unless reader.read_array_size == 3

    # Amber writes the shortest encoding, compared as bytes; any other
    # valid encoding of `{1: 24}` is checked by structure, as before, and
    # authenticated exactly as received.
    # Headers of up to 16 bytes stay on the stack; a 17-to-27-byte legal
    # encoding is read into its own buffer by `read_bytes_into`.
    protected_storage = StaticArray(UInt8, 16).new(0_u8)
    protected_bytes = reader.read_bytes_into(protected_storage.to_slice)
    validate_protected_header(protected_bytes) unless protected_bytes == PROTECTED_HEADER.to_slice

    key_id_storage = StaticArray(UInt8, 64).new(0_u8)
    nonce_storage = StaticArray(UInt8, 12).new(0_u8)
    key_id = nil.as(Bytes?)
    nonce = nil.as(Bytes?)
    reader.read_map_size.times do
      case reader.read_int
      when HEADER_KEY_ID
        raise Error.new if key_id
        key_id = reader.read_bytes_into(key_id_storage.to_slice)
      when HEADER_IV
        raise Error.new if nonce
        nonce = reader.read_bytes_into(nonce_storage.to_slice)
      else
        raise Error.new
      end
    end

    # A ciphertext that fits beside a stack plaintext is read into the
    # stack too; a longer one gets its own buffer.
    ciphertext_storage = uninitialized StaticArray(UInt8, STACK_CIPHERTEXT_BYTES)
    ciphertext = storage.empty? ? reader.read_bytes : reader.read_bytes_into(ciphertext_storage.to_slice)
    reader.finish!
    has_read_the_message = true
    resolved_key_id = key_id || raise Error.new
    resolved_nonce = nonce || raise Error.new
    raise Error.new unless resolved_nonce.size == NONCE_SIZE
    raise Error.new if ciphertext.size < TAG_SIZE
    key = resolve_key(provider, resolved_key_id) || raise Error.new

    message_size = ciphertext.size - TAG_SIZE
    plaintext = message_size <= storage.size ? storage[0, message_size] : Bytes.new(message_size)
    is_authentic = with_encryption_structure(protected_bytes, external_aad) do |associated_data|
      ChaCha20Poly1305.open_into(key, resolved_nonce, ciphertext, associated_data, plaintext)
    end
    raise Error.new unless is_authentic
    plaintext
  rescue CBOR::DecodeError
    raise Error.new
  rescue ex
    # A body that cannot be read says so. Everything else, such as the key
    # provider's `KeyProviderError`, is the server's and is raised as it is.
    raise ex if has_read_the_message || !Amber::Support::RefusedBody.read_failure?(ex, io)
    raise Error.new(Amber::Support::RefusedBody.text_for_client(Amber::Support::RefusedBody::UNREADABLE, ex))
  end

  # Looks up the key for *key_id*. Whatever the provider raises (a key
  # service that is down) is the server's fault, so it is raised as a
  # `KeyProviderError` that keeps the provider's error as its cause.
  private def resolve_key(provider : KeyProvider, key_id : Bytes) : Bytes?
    provider.resolve(key_id)
  rescue ex
    raise KeyProviderError.new("COSE key provider failed: #{ex.message}", cause: ex)
  end

  # Checks a protected header that is not Amber's own shortest encoding:
  # it must still be exactly `{1: 24}`.
  private def validate_protected_header(bytes : Bytes) : Nil
    reader = CBOR::Reader.new(CBOR::ByteReader.new(bytes), 256)
    raise Error.new unless reader.read_map_size == 1
    raise Error.new unless reader.read_int == HEADER_ALGORITHM
    raise Error.new unless reader.read_int == ALG_CHACHA20_POLY1305
    reader.finish!
  rescue CBOR::DecodeError
    raise Error.new
  end

  # Yields the Enc_structure `["Encrypt0", protected, external_aad]`, the
  # AAD of every message, built on the stack when it is short.
  private def with_encryption_structure(protected_bytes : Bytes, external_aad : Bytes, &)
    size = 1 + CBOR.text_size(ENCRYPT0_CONTEXT) +
           CBOR.head_size(protected_bytes.size.to_u64) + protected_bytes.size +
           CBOR.head_size(external_aad.size.to_u64) + external_aad.size
    if size <= ENCRYPTION_STRUCTURE_BYTES
      storage = uninitialized StaticArray(UInt8, ENCRYPTION_STRUCTURE_BYTES)
      yield write_encryption_structure(storage.to_slice[0, size], protected_bytes, external_aad)
    else
      yield write_encryption_structure(Bytes.new(size), protected_bytes, external_aad)
    end
  end

  private def write_encryption_structure(bytes : Bytes, protected_bytes : Bytes, external_aad : Bytes) : Bytes
    io = CBOR::ByteWriter.new(bytes)
    CBOR.write_head(io, 4_u8, 3_u64)
    CBOR.write_text(io, ENCRYPT0_CONTEXT)
    CBOR.write_bytes(io, protected_bytes)
    CBOR.write_bytes(io, external_aad)
    bytes
  end

  # ChaCha20-Poly1305 (RFC 8439), COSE algorithm 24, from Beryl's
  # implementation in Crystal. The COSE profile is portable at the wire
  # level; clients can use CryptoKit, WebCrypto-compatible adapters, or any
  # RFC 8439 implementation.
  module ChaCha20Poly1305
    extend self

    private alias Construction = ::Beryl::Crypto::V1::ChaCha20Poly1305Construction
    private alias DataIndependentTiming = ::Beryl::Crypto::DataIndependentTiming
    private alias Declassification = ::Beryl::Crypto::Declassification
    private alias SecretWiping = ::Beryl::Crypto::SecretWiping

    # Returns the ciphertext of *plaintext* followed by its 16-byte tag.
    def seal(key : Bytes, nonce : Bytes, plaintext : Bytes, aad : Bytes = Bytes.empty) : Bytes
      ciphertext_and_tag = Bytes.new(plaintext.size + TAG_SIZE)
      seal_into(key, nonce, plaintext, aad, ciphertext_and_tag)
      ciphertext_and_tag
    end

    # Writes the ciphertext of *plaintext* and its tag into
    # *ciphertext_and_tag*, a buffer of exactly `plaintext.size + 16` bytes
    # that does not overlap *plaintext*. No cipher object is built.
    def seal_into(key : Bytes, nonce : Bytes, plaintext : Bytes, aad : Bytes, ciphertext_and_tag : Bytes) : Nil
      validate_sizes(key, nonce)
      raise ArgumentError.new("COSE ciphertext buffer must be #{plaintext.size + TAG_SIZE} bytes") unless ciphertext_and_tag.size == plaintext.size + TAG_SIZE
      # In the processor's data-independent timing mode, as Beryl's own
      # `ChaCha20Poly1305#encrypt` runs it.
      DataIndependentTiming.run do
        Construction.seal(key, nonce, aad, plaintext, ciphertext_and_tag[0, plaintext.size], ciphertext_and_tag[plaintext.size, TAG_SIZE])
      end
    end

    # Returns the plaintext of *ciphertext_and_tag*, or nil when the tag does
    # not match. Nothing is decrypted before the tag has been checked.
    def open(key : Bytes, nonce : Bytes, ciphertext_and_tag : Bytes, aad : Bytes = Bytes.empty) : Bytes?
      return nil if ciphertext_and_tag.size < TAG_SIZE

      plaintext = Bytes.new(ciphertext_and_tag.size - TAG_SIZE)
      open_into(key, nonce, ciphertext_and_tag, aad, plaintext) ? plaintext : nil
    end

    # Opens *ciphertext_and_tag* into *plaintext*, a buffer of exactly
    # `ciphertext_and_tag.size - 16` bytes that does not overlap it. Answers
    # false, with *plaintext* zeroed, when the tag does not match.
    def open_into(key : Bytes, nonce : Bytes, ciphertext_and_tag : Bytes, aad : Bytes, plaintext : Bytes) : Bool
      validate_sizes(key, nonce)
      return false if ciphertext_and_tag.size < TAG_SIZE
      message_size = ciphertext_and_tag.size - TAG_SIZE
      raise ArgumentError.new("COSE plaintext buffer must be #{message_size} bytes") unless plaintext.size == message_size

      # As Beryl's own `ChaCha20Poly1305#decrypt` runs it: in the
      # processor's data-independent timing mode, the verdict revealed as
      # public, and the plaintext zeroed when the tag does not match.
      is_authentic = Declassification.reveal(DataIndependentTiming.run do
        Construction.open(key, nonce, aad, ciphertext_and_tag[0, message_size], ciphertext_and_tag[message_size, TAG_SIZE], plaintext)
      end)
      SecretWiping.wipe(plaintext) unless is_authentic
      is_authentic
    end

    private def validate_sizes(key : Bytes, nonce : Bytes) : Nil
      raise ArgumentError.new("COSE key must be #{KEY_SIZE} bytes") unless key.size == KEY_SIZE
      raise ArgumentError.new("COSE nonce must be #{NONCE_SIZE} bytes") unless nonce.size == NONCE_SIZE
    end
  end
end
