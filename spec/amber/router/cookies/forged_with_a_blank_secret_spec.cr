require "../../../spec_helper"

# Cookie values built the way an attacker builds them: from Amber's published
# formats and a guessed secret, without Amber's own signing classes.
private module ForgedCookie
  # Signed for the cookie name *purpose*, or with no name when it is `nil`.
  def self.signed(message : String, secret : String, purpose : String? = nil) : String
    data = Base64.strict_encode(message)
    signed_input = purpose ? "amber.purpose:#{purpose.bytesize}:#{purpose}:#{data}" : data
    "#{data}--#{Base64.strict_encode(Amber::Support::MessageAuthentication.authentication_tag(:sha256, secret, signed_input))}"
  end

  # Format version 2: XChaCha20-Poly1305 under an HKDF-SHA256 key, sealed for
  # the cookie name *purpose*, or with no name when it is `nil`.
  def self.encrypted_version_2(message : String, secret : String, purpose : String? = nil) : Bytes
    key = ::Beryl::Crypto::V1::HKDF(::Beryl::Crypto::V1::SHA256).derive_key(secret, info: Amber::Support::MessageEncryptor::VERSION_2_KEY_PURPOSE, bytesize: 32)
    nonce = Random::Secure.random_bytes(24)
    header = Amber::Support::MessageEncryptor::VERSION_2_HEADER
    associated_data = purpose ? "#{String.new(header)}purpose:#{purpose.bytesize}:#{purpose}".to_slice : header
    sealed = ::Beryl::Crypto::V1::XChaCha20Poly1305.new(key).encrypt(message, nonce: nonce, associated_data: associated_data)
    join(header, nonce, sealed)
  end

  # Format version 1: AES-256-CBC and HMAC-SHA256 under two derived keys.
  def self.encrypted_version_1(message : String, secret : String) : Bytes
    version_1(message,
      encryption_key: Amber::Support::MessageAuthentication.authentication_tag(:sha256, secret, "amber.encryption"),
      signing_key: Amber::Support::MessageAuthentication.authentication_tag(:sha256, secret, "amber.signing"))
  end

  # Format version 1 with the secret itself as both keys; it needs 32 bytes.
  def self.encrypted_with_single_key(message : String, secret : String) : Bytes
    version_1(message, encryption_key: secret.to_slice[0, 32], signing_key: secret.to_slice)
  end

  private def self.version_1(message : String, encryption_key : Bytes, signing_key : Bytes) : Bytes
    initialization_vector = Random::Secure.random_bytes(16)
    ciphertext = ::Beryl::Crypto::Compatibility::AESCBC.new(encryption_key).encrypt(message, initialization_vector: initialization_vector)
    body = join(ciphertext, initialization_vector)
    join(body, Amber::Support::MessageAuthentication.authentication_tag(:sha256, signing_key, body))
  end

  private def self.join(*list_of_parts : Bytes) : Bytes
    joined = IO::Memory.new
    list_of_parts.each { |part| joined.write(part) }
    joined.to_slice
  end
end

# Runs the block with *secret* configured, *previous_secrets* in rotation and
# the session in a signed cookie, whatever store earlier specs left behind.
private def with_secrets(secret : String, previous_secrets : Array(String), &) : Nil
  settings = Amber.settings
  earlier_secret = settings.server.secret_key_base
  earlier_previous_secrets = settings.previous_secrets
  earlier_session_config = settings.session_config
  settings.secret_key_base = secret
  settings.previous_secrets = previous_secrets
  settings.session = {"key" => "amber.session", "store" => "signed_cookie", "expires" => 0, "adapter" => "memory"}
  begin
    yield
  ensure
    settings.secret_key_base = earlier_secret
    settings.previous_secrets = earlier_previous_secrets
    settings.session = earlier_session_config
  end
end

private def context_with_cookie(name : String, value : String) : HTTP::Server::Context
  create_context(HTTP::Request.new("GET", "/", HTTP::Headers{"Cookie" => "#{name}=#{value}"}))
end

private def signed_cookie(value : String) : String?
  context_with_cookie("user_id", value).cookies.signed["user_id"]
end

private def encrypted_cookie(value : Bytes) : String?
  context_with_cookie("user_id", Base64.strict_encode(value)).cookies.encrypted["user_id"]
end

private LIST_OF_BLANK_SECRETS = ["", " ", " " * 32]
private REAL_SECRET           = "r" * 64
private OLD_SECRET            = "o" * 64

describe "A cookie forged with a blank secret" do
  # No secret, a blank secret, and a real one, each with blank previous secrets.
  ["", " ", REAL_SECRET].each do |configured_secret|
    [Array(String).new, LIST_OF_BLANK_SECRETS].each do |previous_secrets|
      context "with secret_key_base #{configured_secret.inspect} and #{previous_secrets.size} blank previous secrets" do
        it "is refused by the signed and encrypted cookie stores" do
          with_secrets(configured_secret, previous_secrets) do
            LIST_OF_BLANK_SECRETS.each do |blank_secret|
              signed_cookie(ForgedCookie.signed("1", blank_secret, purpose: "user_id")).should be_nil
              encrypted_cookie(ForgedCookie.encrypted_version_2("1", blank_secret, purpose: "user_id")).should be_nil
            end
          end
        end

        it "gives no session" do
          with_secrets(configured_secret, previous_secrets) do
            LIST_OF_BLANK_SECRETS.each do |blank_secret|
              forged_session = ForgedCookie.signed({"user_id" => "1", "id" => "forged-session", "_issued_at" => Time.utc.to_unix.to_s}.to_json, blank_secret, purpose: "amber.session")
              context_with_cookie("amber.session", forged_session).session["user_id"].should be_nil
            end
          end
        end
      end
    end
  end

  it "differs only in its secret from a cookie that is accepted" do
    with_secrets(REAL_SECRET, ["", OLD_SECRET]) do
      [REAL_SECRET, OLD_SECRET].each do |secret|
        signed_cookie(ForgedCookie.signed("1", secret, purpose: "user_id")).should eq "1"
        encrypted_cookie(ForgedCookie.encrypted_version_2("1", secret, purpose: "user_id")).should eq "1"
        context_with_cookie("amber.session", ForgedCookie.signed({"user_id" => "1", "id" => "accepted-session", "_issued_at" => Time.utc.to_unix.to_s}.to_json, secret, purpose: "amber.session")).session["user_id"].should eq "1"
        encryptor = Amber::Support::MessageEncryptor.new(REAL_SECRET, previous_secrets: ["", OLD_SECRET])
        String.new(encryptor.verify_and_decrypt(ForgedCookie.encrypted_version_1("1", secret))).should eq "1"
        String.new(encryptor.verify_and_decrypt(ForgedCookie.encrypted_with_single_key("1", secret))).should eq "1"
      end
    end
  end

  it "is refused by every MessageVerifier and MessageEncryptor method that reads a message" do
    verifier = Amber::Support::MessageVerifier.new(REAL_SECRET, previous_secrets: LIST_OF_BLANK_SECRETS)
    encryptor = Amber::Support::MessageEncryptor.new(REAL_SECRET, previous_secrets: LIST_OF_BLANK_SECRETS)

    LIST_OF_BLANK_SECRETS.each do |blank_secret|
      signed = ForgedCookie.signed("1", blank_secret)
      verifier.verified(signed).should be_nil
      # The digest matches no secret: a blank previous secret is never tried.
      refused = expect_raises(Amber::Exceptions::InvalidSignature) { verifier.verify(signed) }
      refused.message.should eq "Signed message refused: its digest does not match its data under the current or any previous secret"
      refused_raw = expect_raises(Amber::Exceptions::InvalidSignature) { verifier.verify_raw(signed) }
      refused_raw.message.should eq "Signed message refused: its digest does not match its data under the current or any previous secret"

      sealed = ForgedCookie.encrypted_version_2("1", blank_secret)
      expect_raises(Exception, "Decryption failed") { encryptor.verify_and_decrypt(sealed) }
      expect_raises(Exception, "Version 1 message does not decrypt") { encryptor.decrypt(sealed) }
      expect_raises(Exception, "Decryption failed") { encryptor.verify_and_decrypt(ForgedCookie.encrypted_version_1("1", blank_secret)) }
    end
    expect_raises(Exception, "Decryption failed") { encryptor.verify_and_decrypt(ForgedCookie.encrypted_with_single_key("1", " " * 32)) }
  end

  it "cannot be made with MessageVerifier or MessageEncryptor" do
    LIST_OF_BLANK_SECRETS.each do |blank_secret|
      expect_raises(ArgumentError, "not blank") { Amber::Support::MessageVerifier.new(blank_secret) }
      expect_raises(ArgumentError, "not blank") { Amber::Support::MessageEncryptor.new(blank_secret) }
    end
  end
end
