require "../../../spec_helper"

# Signed and encrypted cookie values carry their cookie name inside what is
# signed, so a value moved to another cookie name is refused.
private SECRET = "n" * 64

private def jar_with(name : String, value : String) : Amber::Router::Cookies::Store
  jar = Amber::Router::Cookies::Store.new(nil, SECRET)
  jar.update({name => HTTP::Cookie.new(name, value)})
  jar
end

# The value a jar writes for *name*, as the visitor would send it back.
private def written_value(jar : Amber::Router::Cookies::Store, name : String) : String
  headers = HTTP::Headers.new
  jar.write(headers)
  line = headers.get("Set-Cookie").find!(&.starts_with?("#{name}="))
  line.partition(';').first.partition('=').last
end

describe "signed and encrypted cookie values are bound to their cookie name" do
  describe Amber::Router::Cookies::SignedStore do
    it "reads a value under the name it was set under" do
      jar = Amber::Router::Cookies::Store.new(nil, SECRET)
      jar.signed.set("pref", "dark")

      jar_with("pref", written_value(jar, "pref")).signed["pref"].should eq("dark")
    end

    it "refuses a value set under one name and sent under another" do
      jar = Amber::Router::Cookies::Store.new(nil, SECRET)
      jar.signed.set("pref", %({"user_id":"1","id":"x"}))

      jar_with("amber.session", written_value(jar, "pref")).signed["amber.session"].should be_nil
    end

    it "refuses a value set under a name that differs by one character" do
      jar = Amber::Router::Cookies::Store.new(nil, SECRET)
      jar.signed.set("amber.sessio", "value")

      jar_with("amber.session", written_value(jar, "amber.sessio")).signed["amber.session"].should be_nil
    end

    context "a value written by 2.0.0-beta.21 (signed with no cookie name)" do
      unbound_value = Amber::Support::MessageVerifier.new(SECRET).generate("dark")

      it "is read while the window is open, and reported as read in the old form" do
        signed = Amber::Router::Cookies::SignedStore.new(jar_with("pref", unbound_value), SECRET, unbound_values_accepted: true)

        signed["pref"].should eq("dark")
        signed.read_unbound?("pref").should be_true
      end

      it "is refused once the window has closed" do
        signed = Amber::Router::Cookies::SignedStore.new(jar_with("pref", unbound_value), SECRET, unbound_values_accepted: false)

        signed["pref"].should be_nil
        signed.read_unbound?("pref").should be_false
      end
    end
  end

  describe Amber::Router::Cookies::EncryptedStore do
    it "reads a value under the name it was set under" do
      jar = Amber::Router::Cookies::Store.new(nil, SECRET)
      jar.encrypted.set("token", "abc")

      jar_with("token", written_value(jar, "token")).encrypted["token"].should eq("abc")
    end

    it "refuses a value set under one name and sent under another" do
      jar = Amber::Router::Cookies::Store.new(nil, SECRET)
      jar.encrypted.set("token", "amber.session:forged")

      jar_with("amber.session", written_value(jar, "token")).encrypted["amber.session"].should be_nil
    end

    context "a value written by 2.0.0-beta.21 (sealed with no cookie name)" do
      unbound_value = Base64.strict_encode(Amber::Support::MessageEncryptor.new(SECRET).encrypt_and_sign("abc"))

      it "is read while the window is open, and reported as read in the old form" do
        encrypted = Amber::Router::Cookies::EncryptedStore.new(jar_with("token", unbound_value), SECRET, unbound_values_accepted: true)

        encrypted["token"].should eq("abc")
        encrypted.read_unbound?("token").should be_true
      end

      it "is refused once the window has closed" do
        encrypted = Amber::Router::Cookies::EncryptedStore.new(jar_with("token", unbound_value), SECRET, unbound_values_accepted: false)

        encrypted["token"].should be_nil
      end
    end
  end

  describe Amber::Router::Cookies::UnboundValueWindow do
    context "at the boundary: one second before ACCEPTED_UNTIL" do
      it "is open" do
        Amber::Router::Cookies::UnboundValueWindow.open?(Amber::Router::Cookies::UnboundValueWindow::ACCEPTED_UNTIL - 1.second).should be_true
      end
    end

    context "just past the boundary: ACCEPTED_UNTIL itself" do
      it "is closed" do
        Amber::Router::Cookies::UnboundValueWindow.open?(Amber::Router::Cookies::UnboundValueWindow::ACCEPTED_UNTIL).should be_false
      end
    end
  end

  describe Amber::Support::MessageVerifier do
    verifier = Amber::Support::MessageVerifier.new(SECRET)

    it "verifies a message for the purpose it was signed for" do
      verifier.verified(verifier.generate("m", purpose: "a"), purpose: "a").should eq("m")
    end

    it "refuses a message signed for another purpose" do
      verifier.verified(verifier.generate("m", purpose: "a"), purpose: "b").should be_nil
    end

    it "refuses a message signed with no purpose when a purpose is asked for" do
      verifier.verified(verifier.generate("m"), purpose: "a").should be_nil
    end

    it "refuses a purpose-bound message when no purpose is asked for" do
      verifier.verified(verifier.generate("m", purpose: "a")).should be_nil
    end

    it "verifies a message signed for a purpose under a previous secret" do
      old_verifier = Amber::Support::MessageVerifier.new("o" * 64)
      rotated = Amber::Support::MessageVerifier.new(SECRET, previous_secrets: ["o" * 64])

      rotated.verified(old_verifier.generate("m", purpose: "a"), purpose: "a").should eq("m")
    end
  end

  describe Amber::Support::MessageEncryptor do
    encryptor = Amber::Support::MessageEncryptor.new(SECRET)

    it "opens a message for the purpose it was sealed for" do
      opened = encryptor.decrypt_for(encryptor.encrypt("m", purpose: "a"), purpose: "a")

      String.new(opened.should_not(be_nil)).should eq("m")
    end

    it "refuses a message sealed for another purpose" do
      encryptor.decrypt_for(encryptor.encrypt("m", purpose: "a"), purpose: "b").should be_nil
    end

    it "refuses a message sealed with no purpose when a purpose is asked for" do
      encryptor.decrypt_for(encryptor.encrypt_and_sign("m"), purpose: "a").should be_nil
    end

    it "refuses a purpose-bound message when no purpose is asked for" do
      expect_raises(Exception, "Decryption failed with all available secrets") do
        encryptor.verify_and_decrypt(encryptor.encrypt("m", purpose: "a"))
      end
    end
  end
end
