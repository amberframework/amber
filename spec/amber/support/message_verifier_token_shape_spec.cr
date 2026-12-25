require "../../spec_helper"

module Amber::Support
  SPEC_DIGEST_MISMATCH_MESSAGE = "Signed message refused: its digest does not match its data under the current or any previous secret"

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
          failure.message.should eq "Signed message refused: it has no data before its -- separator"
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
          failure.message.should eq "Signed message refused: it has no digest after its -- separator"
        end
      end
    end

    describe "a token that is not exactly `<data>--<digest>`" do
      it "is refused when text follows a valid digest" do
        verifier = MessageVerifier.new(secret)
        signed = verifier.generate("user_id=42")

        ["#{signed}--tampered", "#{signed}--", "#{signed}--#{signed}", "#{signed}-", "#{signed}x"].each do |token|
          verifier.verified(token).should be_nil
          expect_raises(Amber::Exceptions::InvalidSignature, SPEC_DIGEST_MISMATCH_MESSAGE) { verifier.verify(token) }.message.should eq SPEC_DIGEST_MISMATCH_MESSAGE
          expect_raises(Amber::Exceptions::InvalidSignature, SPEC_DIGEST_MISMATCH_MESSAGE) { verifier.verify_raw(token) }.message.should eq SPEC_DIGEST_MISMATCH_MESSAGE
        end
      end

      it "is refused, without another error, when it has no separator or an empty part" do
        verifier = MessageVerifier.new(secret)
        data, _, digest = verifier.generate("user_id=42").partition("--")

        {
          "not-a-signed-message" => "Signed message refused: it has no -- separator between its data and its digest",
          ""                     => "Signed message refused: it is blank",
          "--"                   => "Signed message refused: it has no data before its -- separator",
          "#{data}--"            => "Signed message refused: it has no digest after its -- separator",
          "--#{digest}"          => "Signed message refused: it has no data before its -- separator",
          data                   => "Signed message refused: it has no -- separator between its data and its digest",
          digest                 => "Signed message refused: it has no -- separator between its data and its digest",
        }.each do |token, message|
          verifier.verified(token).should be_nil
          expect_raises(Amber::Exceptions::InvalidSignature, message) { verifier.verify(token) }.message.should eq message
          expect_raises(Amber::Exceptions::InvalidSignature, message) { verifier.verify_raw(token) }.message.should eq message
        end
      end

      it "is refused under a rotated secret as well" do
        old_verifier = MessageVerifier.new("an older secret, long enough to use")
        signed = old_verifier.generate("user_id=42")
        verifier = MessageVerifier.new(secret, previous_secrets: ["an older secret, long enough to use"])

        verifier.verify(signed).should eq "user_id=42"
        verifier.verified("#{signed}--tampered").should be_nil
        expect_raises(Amber::Exceptions::InvalidSignature, SPEC_DIGEST_MISMATCH_MESSAGE) { verifier.verify_raw("#{signed}--tampered") }.message.should eq SPEC_DIGEST_MISMATCH_MESSAGE
      end
    end

    describe "#verify" do
      it "returns the text of a token it signed" do
        verifier = MessageVerifier.new(secret)
        verifier.verify(verifier.generate("user_id=42")).should eq "user_id=42"
      end

      context "at the boundary: the smallest token" do
        it "accepts the smallest token, and names the shape check one character short of it" do
          verifier = MessageVerifier.new(secret)
          smallest = verifier.generate("")
          verifier.verify(smallest).should eq ""
          data, _, digest = smallest.partition("--")

          {
            "#{data}-#{digest}" => "Signed message refused: it has no -- separator between its data and its digest",
            "-#{digest}"        => "Signed message refused: it has no -- separator between its data and its digest",
            "--#{digest}"       => "Signed message refused: it has no data before its -- separator",
            "#{data}--"         => "Signed message refused: it has no digest after its -- separator",
          }.each do |token, message|
            expect_raises(Amber::Exceptions::InvalidSignature, message) { verifier.verify(token) }.message.should eq message
            expect_raises(Amber::Exceptions::InvalidSignature, message) { verifier.verify_raw(token) }.message.should eq message
          end
        end
      end

      context "just past the boundary: each refusal names its check" do
        it "names the blank check for an empty token and for whitespace alone" do
          verifier = MessageVerifier.new(secret)
          ["", " ", "\t\n "].each do |token|
            expect_raises(Amber::Exceptions::InvalidSignature, "Signed message refused: it is blank") { verifier.verify(token) }.message.should eq "Signed message refused: it is blank"
            expect_raises(Amber::Exceptions::InvalidSignature, "Signed message refused: it is blank") { verifier.verify_raw(token) }.message.should eq "Signed message refused: it is blank"
          end
        end

        it "names the digest check for a digest one character off and for another secret" do
          verifier = MessageVerifier.new(secret)
          signed = verifier.generate("user_id=42")
          last = signed[-2] == 'A' ? 'B' : 'A'
          one_off = "#{signed[0...-2]}#{last}="
          other_secret = MessageVerifier.new("another secret, long enough to sign with").generate("user_id=42")

          [one_off, other_secret].each do |token|
            expect_raises(Amber::Exceptions::InvalidSignature, SPEC_DIGEST_MISMATCH_MESSAGE) { verifier.verify(token) }.message.should eq SPEC_DIGEST_MISMATCH_MESSAGE
            expect_raises(Amber::Exceptions::InvalidSignature, SPEC_DIGEST_MISMATCH_MESSAGE) { verifier.verify_raw(token) }.message.should eq SPEC_DIGEST_MISMATCH_MESSAGE
          end
        end

        it "names the Base64 check for data signed with the secret that is not Base64" do
          verifier = MessageVerifier.new(secret)
          tag = Base64.strict_encode(MessageAuthentication.authentication_tag(:sha256, secret, "!!!!"))
          token = "!!!!--#{tag}"

          expect_raises(Amber::Exceptions::InvalidSignature, "Signed message refused: its data is not valid Base64") { verifier.verify(token) }.message.should eq "Signed message refused: its data is not valid Base64"
          expect_raises(Amber::Exceptions::InvalidSignature, "Signed message refused: its data is not valid Base64") { verifier.verify_raw(token) }.message.should eq "Signed message refused: its data is not valid Base64"
        end

        it "never quotes the secret, the digest or the token" do
          rotated = "an older secret, long enough to use"
          verifier = MessageVerifier.new(secret, previous_secrets: [rotated])
          signed = verifier.generate("user_id=42")
          data, _, digest = signed.partition("--")

          {
            ""                           => "Signed message refused: it is blank",
            "user_id=42"                 => "Signed message refused: it has no -- separator between its data and its digest",
            "--#{digest}"                => "Signed message refused: it has no data before its -- separator",
            "#{data}--"                  => "Signed message refused: it has no digest after its -- separator",
            "#{signed}x"                 => SPEC_DIGEST_MISMATCH_MESSAGE,
            "#{data}--#{digest.reverse}" => SPEC_DIGEST_MISMATCH_MESSAGE,
          }.each do |token, expected_message|
            message = expect_raises(Amber::Exceptions::InvalidSignature, expected_message) { verifier.verify_raw(token) }.message.to_s
            message.should eq expected_message
            [secret, rotated, digest, data, "user_id"].each { |hidden| message.should_not contain hidden }
          end
        end
      end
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

# Signs *data* as it is spelled, as `generate` does for its own spelling.
private def token_with_spelling(secret : String, data : String) : String
  "#{data}--#{Base64.strict_encode(Amber::Support::MessageAuthentication.authentication_tag(:sha256, secret, data))}"
end

describe "the Base64 alphabets of a signed message (RFC 4648 sections 4 and 5)" do
  secret = "agentc-placeholder:spec-signing-secret"

  # Three, two and one bytes: no padding, one `=` and two.
  {
    Bytes[0xff, 0xef, 0xc0] => {"/+/A", "_-_A"},
    Bytes[0xff, 0xe0]       => {"/+A=", "_-A="},
    Bytes[0xfb]             => {"+w==", "-w=="},
  }.each do |bytes, (standard_spelling, url_safe_spelling)|
    it "writes #{standard_spelling}, and reads #{url_safe_spelling} signed with the secret as the same bytes" do
      verifier = Amber::Support::MessageVerifier.new(secret)
      signed = verifier.generate(bytes)
      signed.partition("--").first.should eq standard_spelling
      verifier.verify_raw(signed).should eq bytes

      verifier.verify_raw(token_with_spelling(secret, url_safe_spelling)).should eq bytes
    end
  end

  it "refuses the URL-safe spelling under the tag of the standard one" do
    verifier = Amber::Support::MessageVerifier.new(secret)
    _, _, tag = verifier.generate(Bytes[0xff, 0xef, 0xc0]).partition("--")
    error = expect_raises(Amber::Exceptions::InvalidSignature, "Signed message refused: its digest does not match its data under the current or any previous secret") do
      verifier.verify_raw("_-_A--#{tag}")
    end
    error.message.should eq "Signed message refused: its digest does not match its data under the current or any previous secret"
  end

  it "compares the tag by its standard spelling, so its URL-safe spelling is refused" do
    verifier = Amber::Support::MessageVerifier.new(secret)
    data, _, tag = verifier.generate("").partition("--")
    url_safe_tag = tag.tr("+/", "-_")
    url_safe_tag.should_not eq tag
    Base64.decode(url_safe_tag).should eq Base64.decode(tag)

    verifier.verify("#{data}--#{tag}").should eq ""
    error = expect_raises(Amber::Exceptions::InvalidSignature, "Signed message refused: its digest does not match its data under the current or any previous secret") do
      verifier.verify("#{data}--#{url_safe_tag}")
    end
    error.message.should eq "Signed message refused: its digest does not match its data under the current or any previous secret"
  end

  it "names the check for missing data and for signed data in neither alphabet" do
    verifier = Amber::Support::MessageVerifier.new(secret)
    _, _, tag = verifier.generate("").partition("--")
    {
      "--#{tag}"                          => "Signed message refused: it has no data before its -- separator",
      token_with_spelling(secret, "/+*A") => "Signed message refused: its data is not valid Base64",
    }.each do |token, message|
      error = expect_raises(Amber::Exceptions::InvalidSignature, message) { verifier.verify_raw(token) }
      error.message.should eq message
    end
  end
end
