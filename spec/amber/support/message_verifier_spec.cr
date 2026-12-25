require "../../spec_helper"

module Amber::Support
  # A verifier whose signature check raises the ArgumentError it was given,
  # to reach `verified`'s rescue.
  class RaisingMessageVerifier < MessageVerifier
    def initialize(@error_message : String)
      super("secret")
    end

    def valid_message?(data, digest)
      raise ArgumentError.new(@error_message)
    end
  end

  describe MessageVerifier do
    describe "#verified with an ArgumentError" do
      it "returns nil when the message mentions invalid base64" do
        RaisingMessageVerifier.new("Unexpected byte: invalid base64").verified("data--digest").should be_nil
      end

      it "raises any other ArgumentError" do
        expect_raises(ArgumentError, "something else") do
          RaisingMessageVerifier.new("something else").verified("data--digest")
        end
      end
    end

    describe "#verify_raw with an ArgumentError" do
      it "returns the bytes of a token it signed when no ArgumentError is raised" do
        verifier = MessageVerifier.new("secret")
        verifier.verify_raw(verifier.generate("data")).should eq "data".to_slice
      end

      context "at the boundary: an ArgumentError that mentions invalid base64" do
        it "raises InvalidSignature naming the Base64 check when the message mentions invalid base64" do
          verifier = RaisingMessageVerifier.new("Unexpected byte: invalid base64")
          expect_raises(Amber::Exceptions::InvalidSignature, "Signed message refused: its data is not valid Base64") { verifier.verify("data--digest") }.message.should eq "Signed message refused: its data is not valid Base64"
          expect_raises(Amber::Exceptions::InvalidSignature, "Signed message refused: its data is not valid Base64") { verifier.verify_raw("data--digest") }.message.should eq "Signed message refused: its data is not valid Base64"
        end
      end

      context "just past the boundary: any other ArgumentError" do
        it "raises any other ArgumentError unchanged" do
          verifier = RaisingMessageVerifier.new("something else")
          expect_raises(ArgumentError, "something else") { verifier.verify("data--digest") }.message.should eq "something else"
          expect_raises(ArgumentError, "something else") { verifier.verify_raw("data--digest") }.message.should eq "something else"
        end
      end
    end

    describe "basic signing and verification" do
      it "generates and verifies a signed message" do
        secret = Random::Secure.urlsafe_base64(32)
        verifier = MessageVerifier.new(secret)

        signed = verifier.generate("hello")
        verified = verifier.verify(signed)

        verified.should eq("hello")
      end

      it "returns nil for tampered message via verified" do
        secret = Random::Secure.urlsafe_base64(32)
        verifier = MessageVerifier.new(secret)

        signed = verifier.generate("hello")
        tampered = signed.sub("--", "--tampered")

        verifier.verified(tampered).should be_nil
      end

      it "raises for tampered message via verify" do
        secret = Random::Secure.urlsafe_base64(32)
        verifier = MessageVerifier.new(secret)

        signed = verifier.generate("hello")
        tampered = signed.sub("--", "--tampered")

        failure = expect_raises(Amber::Exceptions::InvalidSignature) do
          verifier.verify(tampered)
        end
        failure.message.should eq "Signed message refused: its digest does not match its data under the current or any previous secret"
      end
    end

    describe "default digest is SHA256" do
      it "defaults to SHA256" do
        secret = Random::Secure.urlsafe_base64(32)
        verifier = MessageVerifier.new(secret)

        signed = verifier.generate("test")
        verified = verifier.verify(signed)
        verified.should eq("test")
      end

      it "SHA256 verifier cannot verify SHA1 signed messages" do
        secret = Random::Secure.urlsafe_base64(32)
        sha1_verifier = MessageVerifier.new(secret, digest: :sha1)
        sha256_verifier = MessageVerifier.new(secret, digest: :sha256)

        signed_sha1 = sha1_verifier.generate("test")
        sha256_verifier.verified(signed_sha1).should be_nil
      end

      it "allows specifying SHA1 digest explicitly" do
        secret = Random::Secure.urlsafe_base64(32)
        verifier = MessageVerifier.new(secret, digest: :sha1)

        signed = verifier.generate("test")
        verified = verifier.verify(signed)
        verified.should eq("test")
      end
    end

    describe "key rotation support" do
      it "verifies with current secret" do
        current = Random::Secure.urlsafe_base64(32)
        old = Random::Secure.urlsafe_base64(32)
        verifier = MessageVerifier.new(current, previous_secrets: [old])

        signed = verifier.generate("current data")
        verified = verifier.verify(signed)

        verified.should eq("current data")
      end

      it "verifies messages signed with a previous secret" do
        old_secret = Random::Secure.urlsafe_base64(32)
        new_secret = Random::Secure.urlsafe_base64(32)

        # Sign with old verifier
        old_verifier = MessageVerifier.new(old_secret)
        signed = old_verifier.generate("old data")

        # Verify with new verifier that knows about old secret
        new_verifier = MessageVerifier.new(new_secret, previous_secrets: [old_secret])
        verified = new_verifier.verified(signed)

        verified.should eq("old data")
      end

      it "always signs with the current secret" do
        current = Random::Secure.urlsafe_base64(32)
        old = Random::Secure.urlsafe_base64(32)

        verifier_with_rotation = MessageVerifier.new(current, previous_secrets: [old])
        verifier_current_only = MessageVerifier.new(current)

        signed = verifier_with_rotation.generate("new data")

        # Current-only verifier should be able to verify it
        verified = verifier_current_only.verify(signed)
        verified.should eq("new data")
      end

      it "tries multiple previous secrets" do
        oldest = Random::Secure.urlsafe_base64(32)
        older = Random::Secure.urlsafe_base64(32)
        current = Random::Secure.urlsafe_base64(32)

        # Sign with oldest key
        oldest_verifier = MessageVerifier.new(oldest)
        signed = oldest_verifier.generate("very old data")

        # New verifier should find it in rotation chain
        new_verifier = MessageVerifier.new(current, previous_secrets: [older, oldest])
        verified = new_verifier.verified(signed)

        verified.should eq("very old data")
      end

      it "returns nil when no secret can verify" do
        secret1 = Random::Secure.urlsafe_base64(32)
        secret2 = Random::Secure.urlsafe_base64(32)
        secret3 = Random::Secure.urlsafe_base64(32)

        verifier1 = MessageVerifier.new(secret1)
        signed = verifier1.generate("data")

        verifier2 = MessageVerifier.new(secret2, previous_secrets: [secret3])
        verifier2.verified(signed).should be_nil
      end

      it "raises via verify when no secret can verify" do
        secret1 = Random::Secure.urlsafe_base64(32)
        secret2 = Random::Secure.urlsafe_base64(32)

        verifier1 = MessageVerifier.new(secret1)
        signed = verifier1.generate("data")

        verifier2 = MessageVerifier.new(secret2)
        failure = expect_raises(Amber::Exceptions::InvalidSignature) do
          verifier2.verify(signed)
        end
        failure.message.should eq "Signed message refused: its digest does not match its data under the current or any previous secret"
      end

      it "verify_raw works with key rotation" do
        old_secret = Random::Secure.urlsafe_base64(32)
        new_secret = Random::Secure.urlsafe_base64(32)

        old_verifier = MessageVerifier.new(old_secret)
        signed = old_verifier.generate("raw data")

        new_verifier = MessageVerifier.new(new_secret, previous_secrets: [old_secret])
        result = String.new(new_verifier.verify_raw(signed))
        result.should eq("raw data")
      end
    end

    describe "valid_message?" do
      it "returns true for valid data and digest" do
        secret = Random::Secure.urlsafe_base64(32)
        verifier = MessageVerifier.new(secret)

        signed = verifier.generate("test")
        data, digest = signed.split("--")
        verifier.valid_message?(data, digest).should be_true
      end

      it "returns false for empty data" do
        secret = Random::Secure.urlsafe_base64(32)
        verifier = MessageVerifier.new(secret)

        verifier.valid_message?("", "some_digest").should be_false
      end

      it "returns false for empty digest" do
        secret = Random::Secure.urlsafe_base64(32)
        verifier = MessageVerifier.new(secret)

        verifier.valid_message?("some_data", "").should be_false
      end
    end

    describe "the tag of each digest (RFC 2104 section 2)" do
      {:sha256 => 32_u8, :sha384 => 48_u8, :sha512 => 64_u8, :sha1 => 20_u8}.each do |digest_name, tag_bytesize|
        it "is #{tag_bytesize} bytes for #{digest_name.inspect}" do
          verifier = MessageVerifier.new("secret", digest: digest_name)
          ["", "field"].each do |value|
            signed = verifier.generate(value)
            _, _, tag = signed.partition("--")
            Base64.decode(tag).size.should eq tag_bytesize
            verifier.verify(signed).should eq value
          end
        end
      end

      it "is the SHA-256 tag when no digest is named" do
        signed = MessageVerifier.new("secret").generate("field")
        signed.should eq MessageVerifier.new("secret", digest: :sha256).generate("field")
        signed.should_not eq MessageVerifier.new("secret", digest: :sha512).generate("field")
      end

      it "refuses a digest outside the set" do
        message = "Amber signs messages with :sha256, :sha384, :sha512, :sha1; :md5 is not one of them"
        error = expect_raises(ArgumentError, message) { MessageVerifier.new("secret", digest: :md5) }
        error.message.should eq message
      end
    end
  end
end
