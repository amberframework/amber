require "../../spec_helper"

module Amber::Support
  describe MessageVerifier do
    secret = "agentc-placeholder:spec-signing-secret"

    describe "#generate" do
      it "keeps ordinary signed values readable" do
        verifier = MessageVerifier.new(secret)
        verifier.verify(verifier.generate("field")).should eq "field"
      end

      context "at the boundary: an empty message" do
        it "preserves the empty marker and both published token shapes" do
          verifier = MessageVerifier.new(secret)
          ordinary = ".--pIxcqtTXVSHYam0wIH63+FV2KUOxUVzJnx164SSFKv4="
          bound = ".--OBdj6j0AoodAUV3vuASFdD2PkYwHPI8PSPeRjMASIzY="
          verifier.generate("").should eq ordinary
          verifier.generate("".to_slice).should eq ordinary
          verifier.verify(ordinary).should eq ""
          verifier.generate("", "example").should eq bound
          verifier.generate("".to_slice, "example").should eq bound
          verifier.verified(bound, "example").should eq ""
          verifier.verified(bound, "other").should be_nil
        end

        it "round trips empty text and bytes in both signing modes" do
          verifier = MessageVerifier.new(secret)
          verifier.verify(verifier.generate("")).should eq ""
          verifier.verified(verifier.generate("", "example"), "example").should eq ""
          verifier.verify_raw(verifier.generate("".to_slice)).should eq "".to_slice
        end
      end

      context "just past the boundary: missing data" do
        it "refuses a tag without the empty-message marker" do
          verifier = MessageVerifier.new(secret)
          _, _, tag = verifier.generate("").partition("--")
          failure = expect_raises(Amber::Exceptions::InvalidSignature) { verifier.verify("--#{tag}") }
          failure.message.should be_nil
        end
      end
    end

    describe "#verified" do
      it "keeps the message purpose" do
        verifier = MessageVerifier.new(secret)
        verifier.verified(verifier.generate("field", "example"), "example").should eq "field"
      end

      context "at the boundary: empty text" do
        it "returns a present empty string" do
          verifier = MessageVerifier.new(secret)
          verifier.verified(verifier.generate("")).should eq ""
        end
      end

      context "just past the boundary: the wrong purpose" do
        it "refuses the empty message for another purpose" do
          verifier = MessageVerifier.new(secret)
          verifier.verified(verifier.generate("", "one"), "two").should be_nil
        end
      end
    end

    describe "#verify_raw" do
      it "returns the original bytes" do
        verifier = MessageVerifier.new(secret)
        verifier.verify_raw(verifier.generate("field")).should eq "field".to_slice
      end

      context "at the boundary: zero bytes" do
        it "preserves zero bytes across a round trip" do
          verifier = MessageVerifier.new(secret)
          verifier.verify_raw(verifier.generate("")).should be_empty
        end
      end

      context "just past the boundary: a missing signature" do
        it "raises the verification error" do
          verifier = MessageVerifier.new(secret)
          failure = expect_raises(Amber::Exceptions::InvalidSignature) { verifier.verify_raw(".--") }
          failure.message.should be_nil
        end
      end
    end

    describe "a token that is not exactly `<data>--<digest>`" do
      it "is refused when text follows a valid digest" do
        verifier = MessageVerifier.new(secret)
        signed = verifier.generate("user_id=42")

        ["#{signed}--tampered", "#{signed}--", "#{signed}--#{signed}", "#{signed}-", "#{signed}x"].each do |token|
          verifier.verified(token).should be_nil
          expect_raises(Amber::Exceptions::InvalidSignature) { verifier.verify(token) }.message.should be_nil
          expect_raises(Amber::Exceptions::InvalidSignature) { verifier.verify_raw(token) }.message.should be_nil
        end
      end

      it "is refused, without another error, when it has no separator or an empty part" do
        verifier = MessageVerifier.new(secret)
        data, _, digest = verifier.generate("user_id=42").partition("--")

        ["not-a-signed-message", "", "--", "#{data}--", "--#{digest}", data, digest].each do |token|
          verifier.verified(token).should be_nil
          expect_raises(Amber::Exceptions::InvalidSignature) { verifier.verify(token) }.message.should be_nil
          expect_raises(Amber::Exceptions::InvalidSignature) { verifier.verify_raw(token) }.message.should be_nil
        end
      end

      it "is refused under a rotated secret as well" do
        old_verifier = MessageVerifier.new("an older secret, long enough to use")
        signed = old_verifier.generate("user_id=42")
        verifier = MessageVerifier.new(secret, previous_secrets: ["an older secret, long enough to use"])

        verifier.verify(signed).should eq "user_id=42"
        verifier.verified("#{signed}--tampered").should be_nil
        expect_raises(Amber::Exceptions::InvalidSignature) { verifier.verify_raw("#{signed}--tampered") }.message.should be_nil
      end
    end

    it "still verifies what it generates, text and bytes" do
      verifier = MessageVerifier.new(secret)
      verifier.verify(verifier.generate("user_id=42")).should eq "user_id=42"
      verifier.verify_raw(verifier.generate(Bytes[0, 255, 45, 45])).should eq Bytes[0, 255, 45, 45]
    end
  end

  describe "a signed cookie with text added after its signature" do
    it "reads as absent" do
      cookies = Amber::Router::Cookies::Store.new(secret: "agentc-placeholder:spec-signing-secret")
      cookies.signed["user"] = "42"
      signed_value = cookies["user"].to_s

      tampered = Amber::Router::Cookies::Store.new(secret: "agentc-placeholder:spec-signing-secret")
      tampered.update({"user" => HTTP::Cookie.new("user", "#{signed_value}--tampered")})
      tampered.signed["user"].should be_nil

      intact = Amber::Router::Cookies::Store.new(secret: "agentc-placeholder:spec-signing-secret")
      intact.update({"user" => HTTP::Cookie.new("user", signed_value)})
      intact.signed["user"].should eq "42"
    end
  end
end
