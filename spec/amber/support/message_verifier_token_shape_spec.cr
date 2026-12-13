require "../../spec_helper"

module Amber::Support
  describe MessageVerifier do
    secret = "agentc-placeholder:spec-signing-secret"

    context "at the boundary: an empty message" do
      it "round trips an empty message in both signing modes" do
        verifier = MessageVerifier.new(secret)
        verifier.verify(verifier.generate("")).should eq ""
        verifier.verified(verifier.generate("", "example"), "example").should eq ""
      end
    end

    describe "a token that is not exactly `<data>--<digest>`" do
      it "is refused when text follows a valid digest" do
        verifier = MessageVerifier.new(secret)
        signed = verifier.generate("user_id=42")

        ["#{signed}--tampered", "#{signed}--", "#{signed}--#{signed}", "#{signed}-", "#{signed}x"].each do |token|
          verifier.verified(token).should be_nil
          expect_raises(Amber::Exceptions::InvalidSignature) { verifier.verify(token) }
          expect_raises(Amber::Exceptions::InvalidSignature) { verifier.verify_raw(token) }
        end
      end

      it "is refused, without another error, when it has no separator or an empty part" do
        verifier = MessageVerifier.new(secret)
        data, _, digest = verifier.generate("user_id=42").partition("--")

        ["not-a-signed-message", "", "--", "#{data}--", "--#{digest}", data, digest].each do |token|
          verifier.verified(token).should be_nil
          expect_raises(Amber::Exceptions::InvalidSignature) { verifier.verify(token) }
          expect_raises(Amber::Exceptions::InvalidSignature) { verifier.verify_raw(token) }
        end
      end

      it "is refused under a rotated secret as well" do
        old_verifier = MessageVerifier.new("an older secret, long enough to use")
        signed = old_verifier.generate("user_id=42")
        verifier = MessageVerifier.new(secret, previous_secrets: ["an older secret, long enough to use"])

        verifier.verify(signed).should eq "user_id=42"
        verifier.verified("#{signed}--tampered").should be_nil
        expect_raises(Amber::Exceptions::InvalidSignature) { verifier.verify_raw("#{signed}--tampered") }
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
