require "../../../spec_helper"

# A store for a request that carried the `Cookie` header *cookie_header*.
private def store_for(cookie_header : String) : Amber::Router::Cookies::Store
  store = Amber::Router::Cookies::Store.new
  store.update(Amber::Router::Cookies::Store.from_headers(HTTP::Headers{"Cookie" => cookie_header}))
  store
end

private def set_cookie_headers(store : Amber::Router::Cookies::Store) : Array(String)
  headers = HTTP::Headers.new
  store.write(headers)
  headers.get?("Set-Cookie") || [] of String
end

private def expiration_of(wire_name : String) : String
  "#{wire_name}=; path=/; expires=Thu, 01 Jan 1970 00:00:00 GMT"
end

describe Amber::Router::Cookies::Store, "deleting by the name given to #set" do
  {
    "a plain name"   => {"theme", "theme"},
    "a space"        => {"my theme", "my+theme"},
    "a percent sign" => {"100%", "100%25"},
  }.each do |description, (name, wire_name)|
    it "expires a cookie set on this response under #{description}" do
      store = Amber::Router::Cookies::Store.new
      store.set(name, "dark")

      store.delete(name).should eq "dark"

      store.deleted?(name).should be_true
      store[wire_name].should be_nil
      set_cookie_headers(store).should eq [expiration_of(wire_name)]
    end

    it "expires a cookie the browser sent back under #{description}" do
      store = store_for("#{wire_name}=dark")

      store.delete(name).should eq "dark"

      store.deleted?(name).should be_true
      store[wire_name].should be_nil
      set_cookie_headers(store).should eq [expiration_of(wire_name)]
    end
  end

  it "still expires a cookie named in its encoded form" do
    store = store_for("my+theme=dark")

    store.delete("my+theme").should eq "dark"

    store.deleted?("my+theme").should be_true
    set_cookie_headers(store).should eq [expiration_of("my+theme")]
  end

  it "expires a browser's cookie whose own name holds a percent sign" do
    store = store_for("100%=dark")

    store.delete("100%").should eq "dark"

    store.deleted?("100%").should be_true
    set_cookie_headers(store).should eq [expiration_of("100%")]
  end

  it "expires the cookie #set wrote and keeps another that has the given name on the wire" do
    store = store_for("100%=other; 100%25=dark")

    store.delete("100%").should eq "dark"

    store.deleted?("100%").should be_true
    store["100%25"].should be_nil
    store["100%"].should eq "other"
    set_cookie_headers(store).should eq [expiration_of("100%25")]
    store.deleted?("100%").should be_false
    store["100%"].should eq "other"
  end

  it "is no longer deleted once set again under the same name" do
    store = store_for("my+theme=dark")
    store.delete("my theme").should eq "dark"
    store.deleted?("my theme").should be_true
    store["my+theme"].should be_nil

    store.set("my theme", "light")

    store["my+theme"].should eq "light"
    store.deleted?("my theme").should be_false
    set_cookie_headers(store).should eq ["my+theme=light; path=/"]
    store.deleted?("my theme").should be_false
    store.has_cookies_to_write?.should be_false
  end

  it "expires nothing for a name the store does not hold" do
    store = store_for("theme=dark")

    store.delete("my theme").should be_nil

    store.deleted?("my theme").should be_false
    set_cookie_headers(store).should be_empty
  end

  context "state transitions across repeated calls" do
    it "expires the literal cookie on a second delete after the encoded one is already gone" do
      store = store_for("100%=other; 100%25=dark")

      store.delete("100%").should eq "dark"
      store.deleted?("100%").should be_true
      store["100%25"].should be_nil
      store["100%"].should eq "other"

      store.delete("100%").should eq "other"
      store.deleted?("100%").should be_true
      store["100%"].should be_nil

      store.delete("100%").should be_nil
      store.deleted?("100%").should be_true
      set_cookie_headers(store).should eq [expiration_of("100%25"), expiration_of("100%")]
      store.deleted?("100%").should be_false
      store.has_cookies_to_write?.should be_false
    end

    it "keeps a pending expiration when delete is called again for the same encoded name" do
      store = store_for("my+theme=dark")

      store.delete("my theme").should eq "dark"
      store.deleted?("my theme").should be_true
      store["my+theme"].should be_nil

      store.delete("my theme").should be_nil
      store.deleted?("my theme").should be_true

      set_cookie_headers(store).should eq [expiration_of("my+theme")]
      store.deleted?("my theme").should be_false
      set_cookie_headers(store).should be_empty
    end

    it "forgets a queued encoded-name expiration after discard_waiting" do
      store = store_for("my+theme=dark")

      store.delete("my theme").should eq "dark"
      store.deleted?("my theme").should be_true
      store["my+theme"].should be_nil

      store.discard_waiting

      store.deleted?("my theme").should be_false
      store["my+theme"].should be_nil
      store.has_cookies_to_write?.should be_false
      set_cookie_headers(store).should be_empty
    end
  end

  context "at the boundary: 1-byte cookie names" do
    {
      "a plain token"  => {"a", "a"},
      "a space"        => {" ", "+"},
      "a percent sign" => {"%", "%25"},
    }.each do |description, (name, wire_name)|
      it "expires a 1-byte response cookie for #{description}" do
        store = Amber::Router::Cookies::Store.new
        store.set(name, "dark")

        store.delete(name).should eq "dark"

        store.deleted?(name).should be_true
        store[wire_name].should be_nil
        set_cookie_headers(store).should eq [expiration_of(wire_name)]
        store.deleted?(name).should be_false
      end

      it "expires a 1-byte request cookie for #{description}" do
        store = store_for("#{wire_name}=dark")

        store.delete(name).should eq "dark"

        store.deleted?(name).should be_true
        store[wire_name].should be_nil
        set_cookie_headers(store).should eq [expiration_of(wire_name)]
        store.deleted?(name).should be_false
      end
    end
  end

  context "just past the boundary: empty cookie name" do
    it "returns nil and queues nothing for an empty name on #delete and #deleted?" do
      store = store_for("theme=dark")

      store.delete("").should be_nil
      store.deleted?("").should be_false
      store["theme"].should eq "dark"
      store.has_cookies_to_write?.should be_false
      set_cookie_headers(store).should be_empty

      expect_raises(IO::Error, "Invalid cookie name") do
        store.set("", "dark")
      end
      store["theme"].should eq "dark"
      store.has_cookies_to_write?.should be_false
    end
  end

  context "operation-breaking names: invalid UTF-8 and control bytes" do
    {
      "invalid UTF-8" => {String.new(Bytes[0xFF_u8]), "%FF"},
      "CRLF"          => {"\r\n", "%0D%0A"},
      "a NUL byte"    => {"\0", "%00"},
    }.each do |description, (name, wire_name)|
      it "returns nil and queues nothing when #{description} is absent" do
        store = store_for("theme=dark")

        store.delete(name).should be_nil
        store.deleted?(name).should be_false
        store["theme"].should eq "dark"
        store.has_cookies_to_write?.should be_false
        set_cookie_headers(store).should be_empty
      end

      it "expires the percent-encoded wire name without raw bytes when #{description} was set" do
        store = Amber::Router::Cookies::Store.new
        store.set(name, "dark")

        store.delete(name).should eq "dark"

        store.deleted?(name).should be_true
        store[wire_name].should be_nil
        set_cookie_headers(store).should eq [expiration_of(wire_name)]
        store.deleted?(name).should be_false
      end
    end
  end

  context "literal wire names written by wrapper stores" do
    it "expires cookies written by signed, encrypted and permanent stores" do
      store = Amber::Router::Cookies::Store.new
      store.signed.set("sig", "v1")
      store.encrypted.set("enc", "v2")
      store.permanent.set("perm", "v3")

      {"sig", "enc", "perm"}.each do |name|
        store.delete(name).should_not be_nil
        store.deleted?(name).should be_true
        store[name].should be_nil
      end

      set_cookie_headers(store).should eq [
        expiration_of("sig"),
        expiration_of("enc"),
        expiration_of("perm"),
      ]
      {"sig", "enc", "perm"}.each do |name|
        store.deleted?(name).should be_false
      end
    end
  end

  context "deletion attribute boundaries on encoded names" do
    it "accepts 1024-byte path and domain when expiring an encoded name" do
      store = Amber::Router::Cookies::Store.new
      path = "/" + "p" * 1023
      domain = "d" * 1024
      store.set("my theme", "dark")

      store.delete("my theme", path: path, domain: domain).should eq "dark"

      store.deleted?("my theme").should be_true
      store["my+theme"].should be_nil
      set_cookie_headers(store).should eq [
        "my+theme=; domain=#{domain}; path=#{path}; expires=Thu, 01 Jan 1970 00:00:00 GMT",
      ]
      store.deleted?("my theme").should be_false
    end

    it "refuses a 1025-byte path or domain alone without dropping the encoded cookie" do
      store = Amber::Router::Cookies::Store.new
      store.set("my theme", "dark")

      expect_raises(ArgumentError, "Path exceeds 1024 bytes") do
        store.delete("my theme", path: "/" + "p" * 1024)
      end
      store["my+theme"].should eq "dark"
      store.deleted?("my theme").should be_false

      expect_raises(ArgumentError, "Domain exceeds 1024 bytes") do
        store.delete("my theme", domain: "d" * 1025)
      end
      store["my+theme"].should eq "dark"
      store.deleted?("my theme").should be_false

      set_cookie_headers(store).should eq ["my+theme=dark; path=/"]
    end
  end
end

private PROOF_SECRET = "0" * 64

private def store_for_secret(cookie_header : String) : Amber::Router::Cookies::Store
  store = Amber::Router::Cookies::Store.new(secret: PROOF_SECRET)
  store.update(Amber::Router::Cookies::Store.from_headers(HTTP::Headers{"Cookie" => cookie_header}))
  store
end

private def signed_wire_value(name : String, value : String) : String
  Amber::Support::MessageVerifier.new(PROOF_SECRET).generate(value, purpose: name)
end

private def encrypted_wire_value(name : String, value : String) : String
  encryptor = Amber::Support::MessageEncryptor.new(PROOF_SECRET, digest: :sha256)
  Base64.strict_encode(encryptor.encrypt(value, purpose: name))
end

describe Amber::Router::Cookies::Store, "one rule for delete, deleted? and plain_value" do
  it "answers deleted? as false after delete then set for a colliding percent name" do
    store = store_for("100%=x")

    store.delete("100%").should eq "x"
    store.deleted?("100%").should be_true

    store.set("100%", "y")

    store.deleted?("100%").should be_false
    store.plain_value("100%").should eq "y"
    store["100%25"].should eq "y"
    store["100%"].should be_nil
    set_cookie_headers(store).sort.should eq [
      "100%25=y; path=/",
      expiration_of("100%"),
    ]
  end

  it "reads a cookie set under a space name through plain_value while keeping get and [] literal" do
    store = Amber::Router::Cookies::Store.new
    store.set("my theme", "dark")

    store.plain_value("my theme").should eq "dark"
    store.get("my theme").should be_nil
    store["my theme"].should be_nil
    store.get("my+theme").should eq "dark"
    store["my+theme"].should eq "dark"
  end

  it "still reads a request cookie named my+theme through plain_value" do
    store = store_for("my+theme=dark")

    store.plain_value("my+theme").should eq "dark"
    store.plain_value("my theme").should eq "dark"
    store["my+theme"].should eq "dark"
  end

  it "prefers the encoded cookie over the literal cookie in plain_value and falls back after delete" do
    store = store_for("100%=other+val; 100%25=dark+val")

    store.plain_value("100%").should eq "dark val"
    store.delete("100%").should eq "dark+val"
    store.plain_value("100%").should eq "other val"
    store.delete("100%").should eq "other+val"
    store.plain_value("100%").should be_nil
  end

  it "keeps deleted? true when the encoded name is waiting to expire and the literal name is waiting to set" do
    store = store_for("100%=other; 100%25=dark")

    store.delete("100%").should eq "dark"
    store["100%"] = HTTP::Cookie.new("100%", "fresh")

    store.deleted?("100%").should be_true
    store.signed.deleted?("100%").should be_false
    set_cookie_headers(store).sort.should eq [
      expiration_of("100%25"),
      "100%=fresh",
    ]
  end

  it "answers deleted? as false while 100%25 stays live on the request after permanent.delete(\"100%\")" do
    store = store_for("100%=x; 100%25=y")

    store.permanent.delete("100%").should eq "x"

    store.plain_value("100%").should eq "y"
    store.deleted?("100%").should be_false
    store.permanent.deleted?("100%").should be_true
    set_cookie_headers(store).should eq ["100%=; path=/; expires=Thu, 01 Jan 1970 00:00:00 GMT"]
  end

  it "answers deleted? as false after permanent.delete(\"100%\") followed by set(\"100%\", \"y\")" do
    store = store_for("100%=x; 100%25=y")

    store.permanent.delete("100%").should eq "x"
    store.set("100%", "y")

    store.plain_value("100%").should eq "y"
    store.deleted?("100%").should be_false
    store.permanent.deleted?("100%").should be_true
    set_cookie_headers(store).should eq ["100%=; path=/; expires=Thu, 01 Jan 1970 00:00:00 GMT"]
  end

  it "answers deleted? as false while cart%21 stays live after signed.delete(\"cart!\"), before and after set(\"cart!\", \"plain\")" do
    signed_val = signed_wire_value("cart!", "items")

    before_set = store_for_secret("cart!=#{signed_val}; cart%21=plain")
    before_set.signed.delete("cart!").should eq "items"
    before_set.plain_value("cart!").should eq "plain"
    before_set.deleted?("cart!").should be_false
    before_set.signed.deleted?("cart!").should be_true
    set_cookie_headers(before_set).should eq ["cart!=; path=/; expires=Thu, 01 Jan 1970 00:00:00 GMT"]

    after_set = store_for_secret("cart!=#{signed_val}; cart%21=plain")
    after_set.signed.delete("cart!").should eq "items"
    after_set.set("cart!", "plain")
    after_set.plain_value("cart!").should eq "plain"
    after_set.deleted?("cart!").should be_false
    after_set.signed.deleted?("cart!").should be_true
    set_cookie_headers(after_set).should eq ["cart!=; path=/; expires=Thu, 01 Jan 1970 00:00:00 GMT"]
  end

  it "answers deleted? as false while cart%21 stays live after encrypted.delete(\"cart!\"), before and after set(\"cart!\", \"plain\")" do
    enc_val = encrypted_wire_value("cart!", "items")

    before_set = store_for_secret("cart!=#{enc_val}; cart%21=plain")
    before_set.encrypted.delete("cart!").should eq "items"
    before_set.plain_value("cart!").should eq "plain"
    before_set.deleted?("cart!").should be_false
    before_set.encrypted.deleted?("cart!").should be_true
    set_cookie_headers(before_set).should eq ["cart!=; path=/; expires=Thu, 01 Jan 1970 00:00:00 GMT"]

    after_set = store_for_secret("cart!=#{enc_val}; cart%21=plain")
    after_set.encrypted.delete("cart!").should eq "items"
    after_set.set("cart!", "plain")
    after_set.plain_value("cart!").should eq "plain"
    after_set.deleted?("cart!").should be_false
    after_set.encrypted.deleted?("cart!").should be_true
    set_cookie_headers(after_set).should eq ["cart!=; path=/; expires=Thu, 01 Jan 1970 00:00:00 GMT"]
  end

  context "at the boundary: 1-byte cookie names and empty values on #plain_value" do
    {
      "a plain token"  => {"a", "a"},
      "a space"        => {" ", "+"},
      "a percent sign" => {"%", "%25"},
    }.each do |description, (name, wire_name)|
      it "reads a 1-byte name for #{description} and distinguishes empty value from absence" do
        store = Amber::Router::Cookies::Store.new
        store.plain_value(name).should be_nil

        store.set(name, "")
        store.plain_value(name).should eq ""
        store[wire_name].should eq ""

        store.set(name, "a +%;café")
        store.plain_value(name).should eq "a +%;café"
      end
    end
  end

  context "just past the boundary: empty and operation-breaking names on #plain_value" do
    it "returns nil for an empty name" do
      store = store_for("theme=dark")
      store.plain_value("").should be_nil
    end

    {
      "invalid UTF-8" => {String.new(Bytes[0xFF_u8]), "%FF"},
      "CRLF"          => {"\r\n", "%0D%0A"},
      "a NUL byte"    => {"\0", "%00"},
    }.each do |description, (name, wire_name)|
      it "returns nil when #{description} is absent and decodes when set" do
        store = store_for("theme=dark")
        store.plain_value(name).should be_nil

        store.set(name, "a +%;café")
        store[wire_name].should eq "a+%2B%25%3Bcaf%C3%A9"
        store.plain_value(name).should eq "a +%;café"
      end
    end
  end
end

describe Amber::Router::Cookies::AbstractStore do
  describe "#delete" do
    it "expires cart! and keeps cart%21 when deleting through the signed store" do
      signed_val = signed_wire_value("cart!", "items")
      store = store_for_secret("cart!=#{signed_val}; cart%21=plain")

      store.signed.delete("cart!").should eq "items"

      store.signed.deleted?("cart!").should be_true
      store.signed["cart!"].should be_nil
      store["cart!"].should be_nil
      store["cart%21"].should eq "plain"
      set_cookie_headers(store).should eq [expiration_of("cart!")]
      store.signed.deleted?("cart!").should be_false
      store["cart%21"].should eq "plain"
    end

    it "expires cart! and keeps cart%21 when deleting through the encrypted store" do
      enc_val = encrypted_wire_value("cart!", "items")
      store = store_for_secret("cart!=#{enc_val}; cart%21=plain")

      store.encrypted.delete("cart!").should eq "items"

      store.encrypted.deleted?("cart!").should be_true
      store.encrypted["cart!"].should be_nil
      store["cart!"].should be_nil
      store["cart%21"].should eq "plain"
      set_cookie_headers(store).should eq [expiration_of("cart!")]
      store.encrypted.deleted?("cart!").should be_false
      store["cart%21"].should eq "plain"
    end

    it "expires cart! and keeps cart%21 when deleting through the permanent store" do
      store = store_for_secret("cart!=a+b%3Bitems; cart%21=plain")

      store.permanent.delete("cart!").should eq "a b;items"

      store.permanent.deleted?("cart!").should be_true
      store.permanent["cart!"].should be_nil
      store["cart!"].should be_nil
      store["cart%21"].should eq "plain"
      set_cookie_headers(store).should eq [expiration_of("cart!")]
      store.permanent.deleted?("cart!").should be_false
      store["cart%21"].should eq "plain"
    end

    it "returns nil and leaves cart%21 alone when cart! is absent on signed, encrypted and permanent stores" do
      [WrapperKind::Signed, WrapperKind::Encrypted, WrapperKind::Permanent].each do |kind|
        store = store_for_secret("cart%21=plain")
        wrapper = wrapper_view(store, kind)

        wrapper.delete("cart!").should be_nil

        wrapper.deleted?("cart!").should be_false
        store["cart%21"].should eq "plain"
        store.has_cookies_to_write?.should be_false
        set_cookie_headers(store).should be_empty
      end
    end

    it "returns an empty string when expiring an empty cookie in signed, encrypted and permanent stores" do
      [WrapperKind::Signed, WrapperKind::Encrypted, WrapperKind::Permanent].each do |kind|
        store = Amber::Router::Cookies::Store.new(secret: PROOF_SECRET)
        wrapper = wrapper_view(store, kind)
        wrapper.set("cart!", "")

        wrapper.delete("cart!").should eq ""

        wrapper.deleted?("cart!").should be_true
        wrapper["cart!"].should be_nil
        set_cookie_headers(store).should eq [expiration_of("cart!")]
      end
    end

    it "returns nil and still expires a tampered cookie on signed and encrypted stores" do
      [WrapperKind::Signed, WrapperKind::Encrypted].each do |kind|
        store = store_for_secret("cart!=tampered; cart%21=plain")
        wrapper = wrapper_view(store, kind)

        wrapper.get("cart!").should be_nil
        wrapper.delete("cart!").should be_nil

        wrapper.deleted?("cart!").should be_true
        store["cart!"].should be_nil
        store["cart%21"].should eq "plain"
        set_cookie_headers(store).should eq [expiration_of("cart!")]
      end
    end

    context "at the boundary: 1-byte cookie names and 1024-byte deletion attributes" do
      {"a", "!", "%"}.each do |name|
        it "expires 1-byte name #{name.inspect} on signed, encrypted and permanent stores" do
          [WrapperKind::Signed, WrapperKind::Encrypted, WrapperKind::Permanent].each do |kind|
            store = Amber::Router::Cookies::Store.new(secret: PROOF_SECRET)
            wrapper = wrapper_view(store, kind)
            wrapper.set(name, "v")

            wrapper.delete(name).should eq "v"

            wrapper.deleted?(name).should be_true
            wrapper[name].should be_nil
            set_cookie_headers(store).should eq [expiration_of(name)]
            wrapper.deleted?(name).should be_false
          end
        end
      end

      it "accepts 1024-byte path and domain on signed, encrypted and permanent stores" do
        path = "/" + "p" * 1023
        domain = "d" * 1024
        [WrapperKind::Signed, WrapperKind::Encrypted, WrapperKind::Permanent].each do |kind|
          store = Amber::Router::Cookies::Store.new(secret: PROOF_SECRET)
          wrapper = wrapper_view(store, kind)
          wrapper.set("cart!", "v")

          wrapper.delete("cart!", path: path, domain: domain).should eq "v"

          wrapper.deleted?("cart!").should be_true
          set_cookie_headers(store).should eq [
            "cart!=; domain=#{domain}; path=#{path}; expires=Thu, 01 Jan 1970 00:00:00 GMT",
          ]
          wrapper.deleted?("cart!").should be_false
        end
      end

      it "accepts an empty path on signed, encrypted and permanent stores" do
        [WrapperKind::Signed, WrapperKind::Encrypted, WrapperKind::Permanent].each do |kind|
          store = Amber::Router::Cookies::Store.new(secret: PROOF_SECRET)
          wrapper = wrapper_view(store, kind)
          wrapper.set("cart!", "v")

          wrapper.delete("cart!", path: "").should eq "v"

          wrapper.deleted?("cart!").should be_true
          set_cookie_headers(store).should eq [
            "cart!=; path=; expires=Thu, 01 Jan 1970 00:00:00 GMT",
          ]
          wrapper.deleted?("cart!").should be_false
        end
      end

      it "accepts an empty domain on signed, encrypted and permanent stores" do
        [WrapperKind::Signed, WrapperKind::Encrypted, WrapperKind::Permanent].each do |kind|
          store = Amber::Router::Cookies::Store.new(secret: PROOF_SECRET)
          wrapper = wrapper_view(store, kind)
          wrapper.set("cart!", "v")

          wrapper.delete("cart!", domain: "").should eq "v"

          wrapper.deleted?("cart!").should be_true
          set_cookie_headers(store).should eq [
            "cart!=; domain=; path=/; expires=Thu, 01 Jan 1970 00:00:00 GMT",
          ]
          wrapper.deleted?("cart!").should be_false
        end
      end
    end

    context "just past the boundary: empty name, operation-breaking names and 1025-byte attributes" do
      it "returns nil and queues nothing for an empty name or operation-breaking names" do
        bad_names = ["", "my theme", String.new(Bytes[0xFF_u8]), "\r\n", "\0"]
        [WrapperKind::Signed, WrapperKind::Encrypted, WrapperKind::Permanent].each do |kind|
          store = store_for_secret("theme=dark")
          wrapper = wrapper_view(store, kind)

          bad_names.each do |bad_name|
            wrapper.delete(bad_name).should be_nil
            wrapper.deleted?(bad_name).should be_false
          end
          store["theme"].should eq "dark"
          store.has_cookies_to_write?.should be_false
          set_cookie_headers(store).should be_empty

          expect_raises(IO::Error, "Invalid cookie name") do
            wrapper.set("", "dark")
          end
          store.has_cookies_to_write?.should be_false
        end
      end

      it "refuses a 1025-byte path alone without dropping the cookie in signed, encrypted and permanent stores" do
        [WrapperKind::Signed, WrapperKind::Encrypted, WrapperKind::Permanent].each do |kind|
          store = Amber::Router::Cookies::Store.new(secret: PROOF_SECRET)
          wrapper = wrapper_view(store, kind)
          wrapper.set("cart!", "v")

          expect_raises(ArgumentError, "Path exceeds 1024 bytes") do
            wrapper.delete("cart!", path: "/" + "p" * 1024)
          end
          wrapper["cart!"].should eq "v"
          wrapper.deleted?("cart!").should be_false
        end
      end

      it "refuses a 1025-byte domain alone without dropping the cookie in signed, encrypted and permanent stores" do
        [WrapperKind::Signed, WrapperKind::Encrypted, WrapperKind::Permanent].each do |kind|
          store = Amber::Router::Cookies::Store.new(secret: PROOF_SECRET)
          wrapper = wrapper_view(store, kind)
          wrapper.set("cart!", "v")

          expect_raises(ArgumentError, "Domain exceeds 1024 bytes") do
            wrapper.delete("cart!", domain: "d" * 1025)
          end
          wrapper["cart!"].should eq "v"
          wrapper.deleted?("cart!").should be_false
        end
      end
    end
  end

  describe "#deleted?" do
    it "answers only for the cookie's own name independently of the encoded sibling" do
      signed_val = signed_wire_value("cart!", "items")
      store = store_for_secret("cart!=#{signed_val}; cart%21=plain")

      store.delete("cart!").should eq "plain"
      store.deleted?("cart!").should be_true
      store.signed.deleted?("cart!").should be_false
      store.encrypted.deleted?("cart!").should be_false
      store.permanent.deleted?("cart!").should be_false

      store.signed.delete("cart!").should eq "items"
      store.signed.deleted?("cart!").should be_true

      store.set("cart!", "fresh")
      store.deleted?("cart!").should be_false
      store.signed.deleted?("cart!").should be_true

      store.signed.set("cart!", "renewed")
      store.signed.deleted?("cart!").should be_false
      store.deleted?("cart!").should be_false
    end

    context "at the boundary: 1-byte names and deleted then set again" do
      it "tracks deletion and re-assignment on a 1-byte name in signed, encrypted and permanent stores" do
        [WrapperKind::Signed, WrapperKind::Encrypted, WrapperKind::Permanent].each do |kind|
          store = Amber::Router::Cookies::Store.new(secret: PROOF_SECRET)
          wrapper = wrapper_view(store, kind)
          wrapper.set("!", "v1")
          wrapper.deleted?("!").should be_false

          wrapper.delete("!").should eq "v1"
          wrapper.deleted?("!").should be_true

          wrapper.set("!", "v2")
          wrapper.deleted?("!").should be_false
        end
      end
    end

    context "just past the boundary: absent, empty and operation-breaking names" do
      it "answers false for absent, empty and non-token names in signed, encrypted and permanent stores" do
        [WrapperKind::Signed, WrapperKind::Encrypted, WrapperKind::Permanent].each do |kind|
          store = store_for_secret("cart%21=plain")
          wrapper = wrapper_view(store, kind)
          store.delete("cart!")

          ["cart!", "", "my theme", String.new(Bytes[0xFF_u8]), "\r\n", "\0"].each do |name|
            wrapper.deleted?(name).should be_false
          end
        end
      end
    end
  end
end

describe Amber::Router::Cookies::PermanentStore do
  describe "#get" do
    it "reads the literal cart! cookie rather than cart%21 when both are present" do
      store = store_for("cart!=a+b%3Bcaf%C3%A9; cart%21=other")

      store.permanent["cart!"].should eq "a b;café"
      store.permanent.get("cart!").should eq "a b;café"
      store.plain_value("cart!").should eq "other"
    end

    it "returns nil when only the encoded name cart%21 is present" do
      store = store_for("cart%21=other")

      store.permanent["cart!"].should be_nil
      store.permanent.get("cart!").should be_nil
      store.plain_value("cart!").should eq "other"
    end

    context "at the boundary: 1-byte names and empty values" do
      it "reads 1-byte names and distinguishes an empty value from absence" do
        store = store_for("!=; %21=other; a=ok")

        store.permanent.get("!").should eq ""
        store.permanent.get("a").should eq "ok"
        store.permanent.get("z").should be_nil
      end
    end

    context "just past the boundary: empty and operation-breaking names" do
      it "returns nil for an empty name and names with non-token bytes" do
        store = store_for("my+theme=dark; %FF=x; %0D%0A=y; %00=z")

        {"", "my theme", String.new(Bytes[0xFF_u8]), "\r\n", "\0"}.each do |name|
          store.permanent.get(name).should be_nil
        end
      end
    end
  end
end

private enum ProofMove : UInt8
  SetApp1
  SetApp2
  DeleteCaller
  DeleteEncoded
  DeleteBadPath
  AssignLiteralRaw
  DiscardWaiting
  Write
end

private record ProofNameFamily,
  caller : String,
  encoded : String,
  literal : String,
  literal_on_wire : Bool

private record ProofStoreState,
  encoded_cookie : String?,
  literal_cookie : String?,
  encoded_set : String?,
  literal_set : String?,
  encoded_delete : Bool,
  literal_delete : Bool

private def assert_proof_rule(rule : String, held : Bool, detail : String) : Nil
  fail "Rule failed: #{rule} (#{detail})" unless held
end

private def build_proof_store(initial_header : String?, moves : Array(ProofMove), family : ProofNameFamily) : Amber::Router::Cookies::Store
  store = initial_header ? store_for(initial_header) : Amber::Router::Cookies::Store.new
  moves.each do |move|
    case move
    in .set_app1?       then store.set(family.caller, "app1")
    in .set_app2?       then store.set(family.caller, "app2")
    in .delete_caller?  then store.delete(family.caller)
    in .delete_encoded? then store.delete(family.encoded)
    in .delete_bad_path? then begin
      store.delete(family.caller, path: "/" + "p" * 1024)
    rescue ArgumentError
    end
    in .assign_literal_raw? then store[family.literal] = HTTP::Cookie.new(family.literal, "wrap")
    in .discard_waiting?    then store.discard_waiting
    in .write?              then set_cookie_headers(store)
    end
  end
  store
end

private def expected_headers_for(state : ProofStoreState, family : ProofNameFamily) : Array(String)
  headers = [] of String
  if value = state.encoded_set
    headers << "#{family.encoded}=#{value}; path=/"
  end
  if family.literal != family.encoded
    if value = state.literal_set
      headers << "#{family.literal}=#{value}"
    end
  end
  headers << expiration_of(family.encoded) if state.encoded_delete
  if family.literal != family.encoded && state.literal_delete
    headers << expiration_of(family.literal)
  end
  headers.sort
end

private def proof_moves_for(family : ProofNameFamily) : Array(ProofMove)
  moves = [
    ProofMove::SetApp1,
    ProofMove::SetApp2,
    ProofMove::DeleteCaller,
    ProofMove::DeleteBadPath,
    ProofMove::DiscardWaiting,
    ProofMove::Write,
  ]
  moves << ProofMove::DeleteEncoded if family.encoded != family.caller
  moves << ProofMove::AssignLiteralRaw if family.literal_on_wire && family.literal != family.encoded
  moves
end

private def proof_initial_states_for(family : ProofNameFamily) : Array({String?, ProofStoreState})
  empty = ProofStoreState.new(nil, nil, nil, nil, false, false)
  encoded_only = ProofStoreState.new("req_e", nil, nil, nil, false, false)
  entries = [
    {nil, empty},
    {"#{family.encoded}=req_e", encoded_only},
  ] of {String?, ProofStoreState}

  if family.literal_on_wire && family.literal != family.encoded
    literal_only = ProofStoreState.new(nil, "req_l", nil, nil, false, false)
    both = ProofStoreState.new("req_e", "req_l", nil, nil, false, false)
    entries << {"#{family.literal}=req_l", literal_only}
    entries << {"#{family.literal}=req_l; #{family.encoded}=req_e", both}
  end
  entries
end

describe Amber::Router::Cookies::Store, "proof of wire-key rule and state space" do
  it "declares all four presence facts in WIRE_KEY_RULE matching the issue contract" do
    facts_table = {
      {
        Amber::Router::Cookies::Store::WireKeyFacts.new(has_encoded: false, has_literal: false),
        Amber::Router::Cookies::Store::WireKeyChoice::Absent,
        "an absent name resolves to absent",
      },
      {
        Amber::Router::Cookies::Store::WireKeyFacts.new(has_encoded: false, has_literal: true),
        Amber::Router::Cookies::Store::WireKeyChoice::Literal,
        "when only the literal wire name is present, resolve to the literal key",
      },
      {
        Amber::Router::Cookies::Store::WireKeyFacts.new(has_encoded: true, has_literal: false),
        Amber::Router::Cookies::Store::WireKeyChoice::Encoded,
        "when only the encoded name is present, resolve to the encoded key",
      },
      {
        Amber::Router::Cookies::Store::WireKeyFacts.new(has_encoded: true, has_literal: true),
        Amber::Router::Cookies::Store::WireKeyChoice::Encoded,
        "when both encoded and literal names are present, prefer the encoded key that #set wrote",
      },
    }

    assert_proof_rule(
      "WIRE_KEY_RULE covers every combination of encoded and literal presence",
      Amber::Router::Cookies::Store::WIRE_KEY_RULE.size == 4_u8,
      "got size=#{Amber::Router::Cookies::Store::WIRE_KEY_RULE.size}"
    )

    facts_table.each do |facts, expected_choice, rule|
      actual_choice = Amber::Router::Cookies::Store::WIRE_KEY_RULE[facts]
      assert_proof_rule(rule, actual_choice == expected_choice, "facts=#{facts}, got=#{actual_choice}, expected=#{expected_choice}")
    end
  end

  it "walks every reachable state for plain, space and colliding percent names and checks every plain-word rule after every step" do
    families = [
      ProofNameFamily.new(caller: "theme", encoded: "theme", literal: "theme", literal_on_wire: true),
      ProofNameFamily.new(caller: "my theme", encoded: "my+theme", literal: "my theme", literal_on_wire: false),
      ProofNameFamily.new(caller: "100%", encoded: "100%25", literal: "100%", literal_on_wire: true),
    ]

    total_states : UInt8 = 0_u8
    total_steps : UInt16 = 0_u16

    families.each do |family|
      allowed_moves = proof_moves_for(family)
      visited = {} of ProofStoreState => {String?, Array(ProofMove)}
      queue = Deque(ProofStoreState).new

      proof_initial_states_for(family).each do |initial_header, initial_state|
        next if visited.has_key?(initial_state)
        visited[initial_state] = {initial_header, [] of ProofMove}
        queue.push(initial_state)
      end

      while state = queue.shift?
        initial_header, path = visited[state]

        allowed_moves.each do |move|
          total_steps += 1_u16
          store = build_proof_store(initial_header, path, family)
          step_label = "family=#{family.caller.inspect}, init=#{initial_header.inspect}, path=#{path}, move=#{move}"

          next_state = case move
                       in .set_app1?, .set_app2?
                         val = move.set_app1? ? "app1" : "app2"
                         store.set(family.caller, val)
                         assert_proof_rule(
                           "after set(name), deleted?(name) is false for every name",
                           store.deleted?(family.caller) == false,
                           "#{step_label}, got=#{store.deleted?(family.caller)}, expected=false"
                         )
                         if state.encoded_cookie != val || !state.encoded_set.nil?
                           ProofStoreState.new(
                             encoded_cookie: val,
                             literal_cookie: state.literal_cookie,
                             encoded_set: val,
                             literal_set: state.literal_set,
                             encoded_delete: false,
                             literal_delete: state.literal_delete
                           )
                         else
                           state
                         end
                       in .delete_caller?
                         returned = store.delete(family.caller)
                         unless returned.nil?
                           assert_proof_rule(
                             "after delete(name) found a cookie, deleted?(name) is true",
                             store.deleted?(family.caller) == true,
                             "#{step_label}, got=#{store.deleted?(family.caller)}, expected=true"
                           )
                         end
                         if previous = state.encoded_cookie
                           assert_proof_rule(
                             "delete prefers the encoded cookie set wrote over a literal cookie with the same caller name",
                             returned == previous,
                             "#{step_label}, got=#{returned.inspect}, expected=#{previous.inspect}"
                           )
                           ProofStoreState.new(
                             encoded_cookie: nil,
                             literal_cookie: state.literal_cookie,
                             encoded_set: nil,
                             literal_set: state.literal_set,
                             encoded_delete: true,
                             literal_delete: state.literal_delete
                           )
                         elsif family.literal != family.encoded && (previous_literal = state.literal_cookie)
                           assert_proof_rule(
                             "delete falls back to the literal wire cookie when the encoded cookie is absent",
                             returned == previous_literal,
                             "#{step_label}, got=#{returned.inspect}, expected=#{previous_literal.inspect}"
                           )
                           ProofStoreState.new(
                             encoded_cookie: state.encoded_cookie,
                             literal_cookie: nil,
                             encoded_set: state.encoded_set,
                             literal_set: nil,
                             encoded_delete: state.encoded_delete,
                             literal_delete: true
                           )
                         else
                           assert_proof_rule(
                             "delete returns nil and queues nothing when neither encoded nor literal cookie is present",
                             returned.nil?,
                             "#{step_label}, got=#{returned.inspect}, expected=nil"
                           )
                           state
                         end
                       in .delete_encoded?
                         returned = store.delete(family.encoded)
                         unless returned.nil?
                           assert_proof_rule(
                             "after delete(name) found a cookie, deleted?(name) is true",
                             store.deleted?(family.encoded) == true,
                             "#{step_label}, got=#{store.deleted?(family.encoded)}, expected=true"
                           )
                         end
                         if previous = state.encoded_cookie
                           assert_proof_rule(
                             "delete given the encoded wire name expires that cookie and leaves a literal sibling alone",
                             returned == previous,
                             "#{step_label}, got=#{returned.inspect}, expected=#{previous.inspect}"
                           )
                           ProofStoreState.new(
                             encoded_cookie: nil,
                             literal_cookie: state.literal_cookie,
                             encoded_set: nil,
                             literal_set: state.literal_set,
                             encoded_delete: true,
                             literal_delete: state.literal_delete
                           )
                         else
                           assert_proof_rule(
                             "delete returns nil and queues nothing when neither encoded nor literal cookie is present",
                             returned.nil?,
                             "#{step_label}, got=#{returned.inspect}, expected=nil"
                           )
                           state
                         end
                       in .delete_bad_path?
                         any_present = !state.encoded_cookie.nil? || !state.literal_cookie.nil?
                         if any_present
                           raised_expected = false
                           begin
                             store.delete(family.caller, path: "/" + "p" * 1024)
                           rescue ex : ArgumentError
                             raised_expected = ex.message == "Path exceeds 1024 bytes"
                           end
                           assert_proof_rule(
                             "a refused delete leaves cookies, queued sets and queued expirations unchanged",
                             raised_expected,
                             "#{step_label}, expected ArgumentError(\"Path exceeds 1024 bytes\")"
                           )
                         else
                           returned = store.delete(family.caller, path: "/" + "p" * 1024)
                           assert_proof_rule(
                             "delete returns nil and queues nothing when neither encoded nor literal cookie is present",
                             returned.nil?,
                             "#{step_label}, got=#{returned.inspect}, expected=nil"
                           )
                         end
                         state
                       in .assign_literal_raw?
                         store[family.literal] = HTTP::Cookie.new(family.literal, "wrap")
                         ProofStoreState.new(
                           encoded_cookie: state.encoded_cookie,
                           literal_cookie: "wrap",
                           encoded_set: state.encoded_set,
                           literal_set: "wrap",
                           encoded_delete: state.encoded_delete,
                           literal_delete: false
                         )
                       in .discard_waiting?
                         store.discard_waiting
                         ProofStoreState.new(
                           encoded_cookie: state.encoded_cookie,
                           literal_cookie: state.literal_cookie,
                           encoded_set: nil,
                           literal_set: nil,
                           encoded_delete: false,
                           literal_delete: false
                         )
                       in .write?
                         emitted = set_cookie_headers(store).sort
                         expected_emitted = expected_headers_for(state, family)
                         assert_proof_rule(
                           "write emits each queued set and expiration once and drains both queues",
                           emitted == expected_emitted && set_cookie_headers(store).empty?,
                           "#{step_label}, got=#{emitted.inspect}, expected=#{expected_emitted.inspect}"
                         )
                         ProofStoreState.new(
                           encoded_cookie: state.encoded_cookie,
                           literal_cookie: state.literal_cookie,
                           encoded_set: nil,
                           literal_set: nil,
                           encoded_delete: false,
                           literal_delete: false
                         )
                       end

          # Post-step plain-word invariants checked after every move.
          assert_proof_rule(
            "stored value at the encoded wire key matches the state after the move",
            store[family.encoded] == next_state.encoded_cookie,
            "#{step_label}, got=#{store[family.encoded].inspect}, expected=#{next_state.encoded_cookie.inspect}"
          )
          if family.literal != family.encoded
            assert_proof_rule(
              "a distinct literal wire cookie keeps its expected value across every move",
              store[family.literal] == next_state.literal_cookie,
              "#{step_label}, got=#{store[family.literal].inspect}, expected=#{next_state.literal_cookie.inspect}"
            )
          end
          expected_raw_caller = if family.caller == family.encoded
                                  next_state.encoded_cookie
                                elsif family.literal_on_wire
                                  next_state.literal_cookie
                                else
                                  nil
                                end
          assert_proof_rule(
            "store get and [] keep reading the literal wire name without encoding or decoding",
            store.get(family.caller) == expected_raw_caller && store[family.caller] == expected_raw_caller,
            "#{step_label}, got=#{store.get(family.caller).inspect}, expected=#{expected_raw_caller.inspect}"
          )
          expected_plain = if val = next_state.encoded_cookie
                             URI.decode_www_form(val)
                           elsif family.literal != family.encoded && (val = next_state.literal_cookie)
                             URI.decode_www_form(val)
                           else
                             nil
                           end
          assert_proof_rule(
            "plain_value returns the decoded encoded cookie when present, else the decoded literal cookie, else nil",
            store.plain_value(family.caller) == expected_plain,
            "#{step_label}, got=#{store.plain_value(family.caller).inspect}, expected=#{expected_plain.inspect}"
          )
          if family.encoded != family.caller
            expected_encoded_plain = (val = next_state.encoded_cookie) ? URI.decode_www_form(val) : nil
            assert_proof_rule(
              "plain_value given the encoded wire name reads that wire cookie",
              store.plain_value(family.encoded) == expected_encoded_plain,
              "#{step_label}, got=#{store.plain_value(family.encoded).inspect}, expected=#{expected_encoded_plain.inspect}"
            )
          end
          expected_caller_deleted = if !next_state.encoded_cookie.nil? || !next_state.encoded_set.nil?
                                      false
                                    elsif next_state.encoded_delete
                                      true
                                    elsif family.literal != family.encoded && (!next_state.literal_cookie.nil? || !next_state.literal_set.nil?)
                                      false
                                    elsif family.literal != family.encoded && next_state.literal_delete
                                      true
                                    else
                                      false
                                    end
          assert_proof_rule(
            "for deleted?, the URI-encoded name set writes answers first (false while on the request or waiting to be set, true while waiting to expire); when nothing is known under it, the name as given answers the same way",
            store.deleted?(family.caller) == expected_caller_deleted,
            "#{step_label}, got=#{store.deleted?(family.caller)}, expected=#{expected_caller_deleted}"
          )
          if family.encoded != family.caller
            assert_proof_rule(
              "deleted? given the encoded wire name answers only for that wire key",
              store.deleted?(family.encoded) == next_state.encoded_delete,
              "#{step_label}, got=#{store.deleted?(family.encoded)}, expected=#{next_state.encoded_delete}"
            )
          end
          expected_pending = !next_state.encoded_set.nil? || !next_state.literal_set.nil? ||
                             next_state.encoded_delete || next_state.literal_delete
          assert_proof_rule(
            "has_cookies_to_write? reflects queued sets and expirations exactly",
            store.has_cookies_to_write? == expected_pending,
            "#{step_label}, got=#{store.has_cookies_to_write?}, expected=#{expected_pending}"
          )

          # The store is built anew for each step, so its queues are written out last.
          waiting = set_cookie_headers(store).sort
          waiting_names = waiting.map(&.partition('=').first)
          assert_proof_rule(
            "a wire key is never both queued to set and queued to expire",
            waiting_names.uniq.size == waiting_names.size,
            "#{step_label}, got=#{waiting.inspect}"
          )
          expected_waiting = expected_headers_for(next_state, family)
          assert_proof_rule(
            "the queued sets and expirations after a move are exactly the ones its rules allow",
            waiting == expected_waiting,
            "#{step_label}, got=#{waiting.inspect}, expected=#{expected_waiting.inspect}"
          )

          unless visited.has_key?(next_state)
            visited[next_state] = {initial_header, path + [move]}
            queue.push(next_state)
          end
        end
      end

      total_states += visited.size.to_u8
    end

    assert_proof_rule(
      "the in-memory walk explores every reachable state across all three name families",
      total_states == 46_u8 && total_steps == 347_u16,
      "total_states=#{total_states}, total_steps=#{total_steps}"
    )
  end

  it "walks every reachable state for signed, encrypted and permanent stores across colliding and plain names" do
    families = [
      ProofNameFamily.new(caller: "cart!", encoded: "cart%21", literal: "cart!", literal_on_wire: true),
      ProofNameFamily.new(caller: "theme", encoded: "theme", literal: "theme", literal_on_wire: true),
    ]
    kinds = [WrapperKind::Signed, WrapperKind::Encrypted, WrapperKind::Permanent]
    moves = [
      WrapperMove::WrapperSet,
      WrapperMove::WrapperDelete,
      WrapperMove::WrapperDeleteBadPath,
      WrapperMove::PlainSet,
      WrapperMove::PlainDelete,
      WrapperMove::DiscardWaiting,
      WrapperMove::Write,
    ]

    total_states : UInt16 = 0_u16
    total_steps : UInt16 = 0_u16

    kinds.each do |kind|
      families.each do |family|
        initial_wrapper_wire = wrapper_initial_wire(kind, family.literal)
        visited = {} of WrapperWalkState => {String?, Array(WrapperMove)}
        queue = Deque(WrapperWalkState).new

        wrapper_initial_states_for(family, initial_wrapper_wire).each do |initial_header, initial_state|
          next if visited.has_key?(initial_state)
          visited[initial_state] = {initial_header, [] of WrapperMove}
          queue.push(initial_state)
        end

        while state = queue.shift?
          initial_header, path = visited[state]

          moves.each do |move|
            total_steps += 1_u16
            earliest_400d = Time.utc + 400.days
            store = build_wrapper_proof_store(initial_header, path, family, kind)
            wrapper = wrapper_view(store, kind)
            step_label = "kind=#{kind}, family=#{family.caller.inspect}, init=#{initial_header.inspect}, path=#{path}, move=#{move}"
            literal_wire_before = store[family.literal]

            next_state = case move
                         in .wrapper_set?
                           wrapper.set(family.caller, WRAPPER_PLAIN_VALUE)
                           WrapperWalkState.new(
                             literal_value: WrapperSlotValue::WrapperVal,
                             encoded_value: state.encoded_value,
                             literal_pending: WrapperPending::SetWrapper,
                             encoded_pending: state.encoded_pending
                           )
                         in .wrapper_delete?
                           returned = wrapper.delete(family.caller)
                           expected_returned = wrapper_expected_value(state.literal_value, kind)
                           assert_proof_rule(
                             "wrapper delete returns what wrapper get returned before expiration, and expires only the cookie's own name",
                             returned == expected_returned,
                             "#{step_label}, got=#{returned.inspect}, expected=#{expected_returned.inspect}"
                           )
                           if state.literal_value.absent?
                             state
                           else
                             WrapperWalkState.new(
                               literal_value: WrapperSlotValue::Absent,
                               encoded_value: state.encoded_value,
                               literal_pending: WrapperPending::Expire,
                               encoded_pending: state.encoded_pending
                             )
                           end
                         in .wrapper_delete_bad_path?
                           if state.literal_value.absent?
                             returned = wrapper.delete(family.caller, path: "/" + "p" * 1024)
                             assert_proof_rule(
                               "wrapper delete returns nil when the cookie's own name is absent",
                               returned.nil?,
                               "#{step_label}, got=#{returned.inspect}, expected=nil"
                             )
                           else
                             raised_expected = false
                             begin
                               wrapper.delete(family.caller, path: "/" + "p" * 1024)
                             rescue ex : ArgumentError
                               raised_expected = ex.message == "Path exceeds 1024 bytes"
                             end
                             assert_proof_rule(
                               "a refused wrapper delete raises Path exceeds 1024 bytes and leaves cookies, queued sets and queued expirations unchanged",
                               raised_expected,
                               "#{step_label}, expected ArgumentError(\"Path exceeds 1024 bytes\")"
                             )
                           end
                           state
                         in .plain_set?
                           store.set(family.caller, WRAPPER_OTHER_PLAIN)
                           assert_proof_rule(
                             "after set(name), deleted?(name) is false for every name",
                             store.deleted?(family.caller) == false,
                             "#{step_label}, got=#{store.deleted?(family.caller)}, expected=false"
                           )
                           if family.literal == family.encoded
                             if !state.literal_value.plain_val? || state.literal_pending.set_plain? || state.literal_pending.set_wrapper?
                               WrapperWalkState.new(
                                 literal_value: WrapperSlotValue::PlainVal,
                                 encoded_value: WrapperSlotValue::Absent,
                                 literal_pending: WrapperPending::SetPlain,
                                 encoded_pending: WrapperPending::None
                               )
                             else
                               state
                             end
                           else
                             if !state.encoded_value.plain_val? || state.encoded_pending.set_plain?
                               WrapperWalkState.new(
                                 literal_value: state.literal_value,
                                 encoded_value: WrapperSlotValue::PlainVal,
                                 literal_pending: state.literal_pending,
                                 encoded_pending: WrapperPending::SetPlain
                               )
                             else
                               state
                             end
                           end
                         in .plain_delete?
                           returned = store.delete(family.caller)
                           unless returned.nil?
                             assert_proof_rule(
                               "after delete(name) found a cookie, deleted?(name) is true",
                               store.deleted?(family.caller) == true,
                               "#{step_label}, got=#{store.deleted?(family.caller)}, expected=true"
                             )
                           end
                           if family.literal != family.encoded && !state.encoded_value.absent?
                             assert_proof_rule(
                               "plain store delete prefers the encoded cookie over the literal cookie and falls back to the literal cookie when absent",
                               returned == WRAPPER_OTHER_WIRE,
                               "#{step_label}, got=#{returned.inspect}, expected=#{WRAPPER_OTHER_WIRE.inspect}"
                             )
                             WrapperWalkState.new(
                               literal_value: state.literal_value,
                               encoded_value: WrapperSlotValue::Absent,
                               literal_pending: state.literal_pending,
                               encoded_pending: WrapperPending::Expire
                             )
                           elsif !state.literal_value.absent?
                             assert_proof_rule(
                               "plain store delete prefers the encoded cookie over the literal cookie and falls back to the literal cookie when absent",
                               returned == literal_wire_before,
                               "#{step_label}, got=#{returned.inspect}, expected=#{literal_wire_before.inspect}"
                             )
                             WrapperWalkState.new(
                               literal_value: WrapperSlotValue::Absent,
                               encoded_value: state.encoded_value,
                               literal_pending: WrapperPending::Expire,
                               encoded_pending: state.encoded_pending
                             )
                           else
                             assert_proof_rule(
                               "plain store delete returns nil when neither encoded nor literal cookie is present",
                               returned.nil?,
                               "#{step_label}, got=#{returned.inspect}, expected=nil"
                             )
                             state
                           end
                         in .discard_waiting?
                           store.discard_waiting
                           WrapperWalkState.new(
                             literal_value: state.literal_value,
                             encoded_value: state.encoded_value,
                             literal_pending: WrapperPending::None,
                             encoded_pending: WrapperPending::None
                           )
                         in .write?
                           latest_400d = Time.utc + 400.days
                           emitted = set_cookie_headers(store)
                           assert_wrapper_headers_match(
                             emitted,
                             state,
                             family,
                             kind,
                             literal_wire_before,
                             earliest_400d,
                             latest_400d,
                             step_label
                           )
                           assert_proof_rule(
                             "write drains both queues after emitting headers",
                             set_cookie_headers(store).empty?,
                             step_label
                           )
                           WrapperWalkState.new(
                             literal_value: state.literal_value,
                             encoded_value: state.encoded_value,
                             literal_pending: WrapperPending::None,
                             encoded_pending: WrapperPending::None
                           )
                         end

            latest_400d = Time.utc + 400.days
            literal_wire_after = store[family.literal]

            expected_wrapper_read = wrapper_expected_value(next_state.literal_value, kind)
            assert_proof_rule(
              "wrapper get and [] read only the cookie's own name and decode it for that store",
              wrapper.get(family.caller) == expected_wrapper_read && wrapper[family.caller] == expected_wrapper_read,
              "#{step_label}, got=#{wrapper.get(family.caller).inspect}, expected=#{expected_wrapper_read.inspect}"
            )

            expected_raw_literal_present = !next_state.literal_value.absent?
            assert_proof_rule(
              "store get and [] keep reading the literal wire name without decoding",
              store.get(family.literal) == literal_wire_after &&
              !literal_wire_after.nil? == expected_raw_literal_present &&
              (!next_state.literal_value.plain_val? || literal_wire_after == WRAPPER_OTHER_WIRE) &&
              (!next_state.literal_value.tampered? || literal_wire_after == WRAPPER_TAMPERED_WIRE) &&
              (!(next_state.literal_value.wrapper_val? && kind.permanent?) || literal_wire_after == WRAPPER_PLAIN_WIRE),
              "#{step_label}, got=#{literal_wire_after.inspect}, expected_present=#{expected_raw_literal_present}"
            )

            if family.literal != family.encoded
              expected_encoded_wire = next_state.encoded_value.plain_val? ? WRAPPER_OTHER_WIRE : nil
              assert_proof_rule(
                "store get and [] keep the encoded sibling cookie exact on the wire",
                store.get(family.encoded) == expected_encoded_wire && store[family.encoded] == expected_encoded_wire,
                "#{step_label}, got=#{store[family.encoded].inspect}, expected=#{expected_encoded_wire.inspect}"
              )
            end

            expected_plain_val = if family.literal != family.encoded && next_state.encoded_value.plain_val?
                                   WRAPPER_OTHER_PLAIN
                                 elsif wire = literal_wire_after
                                   URI.decode_www_form(wire)
                                 else
                                   nil
                                 end
            assert_proof_rule(
              "plain_value reads the encoded cookie first, then the literal cookie, decoded once",
              store.plain_value(family.caller) == expected_plain_val,
              "#{step_label}, got=#{store.plain_value(family.caller).inspect}, expected=#{expected_plain_val.inspect}"
            )

            assert_proof_rule(
              "wrapper deleted? is true if and only if the cookie's own name is waiting to expire",
              wrapper.deleted?(family.caller) == next_state.literal_pending.expire?,
              "#{step_label}, got=#{wrapper.deleted?(family.caller)}, expected=#{next_state.literal_pending.expire?}"
            )

            expected_store_deleted = if family.literal == family.encoded
                                       next_state.literal_pending.expire?
                                     elsif !next_state.encoded_value.absent? || next_state.encoded_pending.set_plain?
                                       false
                                     elsif next_state.encoded_pending.expire?
                                       true
                                     elsif !next_state.literal_value.absent? || next_state.literal_pending.set_wrapper?
                                       false
                                     elsif next_state.literal_pending.expire?
                                       true
                                     else
                                       false
                                     end
            assert_proof_rule(
              "for store deleted?, the URI-encoded name set writes answers first (false while on the request or waiting to be set, true while waiting to expire); when nothing is known under it, the name as given answers the same way",
              store.deleted?(family.caller) == expected_store_deleted,
              "#{step_label}, got=#{store.deleted?(family.caller)}, expected=#{expected_store_deleted}"
            )

            expected_has_waiting = !next_state.literal_pending.none? || !next_state.encoded_pending.none?
            assert_proof_rule(
              "has_cookies_to_write? reflects queued sets and expirations exactly",
              store.has_cookies_to_write? == expected_has_waiting,
              "#{step_label}, got=#{store.has_cookies_to_write?}, expected=#{expected_has_waiting}"
            )

            waiting_headers = set_cookie_headers(store)
            assert_wrapper_headers_match(
              waiting_headers,
              next_state,
              family,
              kind,
              literal_wire_after,
              earliest_400d,
              latest_400d,
              step_label
            )

            unless visited.has_key?(next_state)
              visited[next_state] = {initial_header, path + [move]}
              queue.push(next_state)
            end
          end
        end

        total_states += visited.size.to_u16
      end
    end

    assert_proof_rule(
      "the wrapper-store walk explores every reachable state across signed, encrypted and permanent stores",
      total_states == 78_u16 && total_steps == 546_u16,
      "total_states=#{total_states}, total_steps=#{total_steps}"
    )
  end
end

private WRAPPER_PLAIN_VALUE   = "w 1"
private WRAPPER_PLAIN_WIRE    = "w+1"
private WRAPPER_OTHER_PLAIN   = "p 1"
private WRAPPER_OTHER_WIRE    = "p+1"
private WRAPPER_TAMPERED_WIRE = "tampered"

private enum WrapperKind : UInt8
  Signed
  Encrypted
  Permanent
end

private enum WrapperMove : UInt8
  WrapperSet
  WrapperDelete
  WrapperDeleteBadPath
  PlainSet
  PlainDelete
  DiscardWaiting
  Write
end

private enum WrapperSlotValue : UInt8
  Absent
  WrapperVal
  PlainVal
  Tampered
end

private enum WrapperPending : UInt8
  None
  SetWrapper
  SetPlain
  Expire
end

private record WrapperWalkState,
  literal_value : WrapperSlotValue,
  encoded_value : WrapperSlotValue,
  literal_pending : WrapperPending,
  encoded_pending : WrapperPending

private def wrapper_view(store : Amber::Router::Cookies::Store, kind : WrapperKind) : Amber::Router::Cookies::AbstractStore
  case kind
  in .signed?
    store.signed
  in .encrypted?
    encrypted = store.encrypted
    if encrypted.is_a?(Amber::Router::Cookies::EncryptedStore)
      encrypted
    else
      raise "Expected Amber::Router::Cookies::EncryptedStore, got #{encrypted.class}"
    end
  in .permanent?
    store.permanent
  end
end

private def wrapper_initial_wire(kind : WrapperKind, name : String) : String
  case kind
  in .signed?    then signed_wire_value(name, WRAPPER_PLAIN_VALUE)
  in .encrypted? then encrypted_wire_value(name, WRAPPER_PLAIN_VALUE)
  in .permanent? then WRAPPER_PLAIN_WIRE
  end
end

private def wrapper_expected_value(slot : WrapperSlotValue, kind : WrapperKind) : String?
  case slot
  in .absent?      then nil
  in .wrapper_val? then WRAPPER_PLAIN_VALUE
  in .plain_val?   then kind.permanent? ? WRAPPER_OTHER_PLAIN : nil
  in .tampered?    then kind.permanent? ? WRAPPER_TAMPERED_WIRE : nil
  end
end

private def wrapper_initial_states_for(family : ProofNameFamily, initial_wrapper_wire : String) : Array({String?, WrapperWalkState})
  empty = WrapperWalkState.new(WrapperSlotValue::Absent, WrapperSlotValue::Absent, WrapperPending::None, WrapperPending::None)
  wrapper_only = WrapperWalkState.new(WrapperSlotValue::WrapperVal, WrapperSlotValue::Absent, WrapperPending::None, WrapperPending::None)
  if family.literal == family.encoded
    plain_only = WrapperWalkState.new(WrapperSlotValue::PlainVal, WrapperSlotValue::Absent, WrapperPending::None, WrapperPending::None)
    [
      {nil, empty},
      {"#{family.literal}=#{initial_wrapper_wire}", wrapper_only},
      {"#{family.literal}=#{WRAPPER_OTHER_WIRE}", plain_only},
    ] of {String?, WrapperWalkState}
  else
    encoded_only = WrapperWalkState.new(WrapperSlotValue::Absent, WrapperSlotValue::PlainVal, WrapperPending::None, WrapperPending::None)
    both = WrapperWalkState.new(WrapperSlotValue::WrapperVal, WrapperSlotValue::PlainVal, WrapperPending::None, WrapperPending::None)
    tampered_and_encoded = WrapperWalkState.new(WrapperSlotValue::Tampered, WrapperSlotValue::PlainVal, WrapperPending::None, WrapperPending::None)
    [
      {nil, empty},
      {"#{family.literal}=#{initial_wrapper_wire}", wrapper_only},
      {"#{family.encoded}=#{WRAPPER_OTHER_WIRE}", encoded_only},
      {"#{family.literal}=#{initial_wrapper_wire}; #{family.encoded}=#{WRAPPER_OTHER_WIRE}", both},
      {"#{family.literal}=#{WRAPPER_TAMPERED_WIRE}; #{family.encoded}=#{WRAPPER_OTHER_WIRE}", tampered_and_encoded},
    ] of {String?, WrapperWalkState}
  end
end

private def build_wrapper_proof_store(initial_header : String?, moves : Array(WrapperMove), family : ProofNameFamily, kind : WrapperKind) : Amber::Router::Cookies::Store
  store = initial_header ? store_for_secret(initial_header) : Amber::Router::Cookies::Store.new(secret: PROOF_SECRET)
  wrapper = wrapper_view(store, kind)
  moves.each do |move|
    case move
    in .wrapper_set?    then wrapper.set(family.caller, WRAPPER_PLAIN_VALUE)
    in .wrapper_delete? then wrapper.delete(family.caller)
    in .wrapper_delete_bad_path? then begin
      wrapper.delete(family.caller, path: "/" + "p" * 1024)
    rescue ArgumentError
    end
    in .plain_set?       then store.set(family.caller, WRAPPER_OTHER_PLAIN)
    in .plain_delete?    then store.delete(family.caller)
    in .discard_waiting? then store.discard_waiting
    in .write?           then set_cookie_headers(store)
    end
  end
  store
end

private def assert_wrapper_headers_match(actual_headers : Array(String), state : WrapperWalkState, family : ProofNameFamily, kind : WrapperKind, literal_wire : String?, earliest_400d : Time, latest_400d : Time, step_label : String) : Nil
  header_names = actual_headers.map(&.partition('=').first)
  assert_proof_rule(
    "a wire key is never both queued to set and queued to expire",
    header_names.uniq.size == header_names.size,
    "#{step_label}, got=#{actual_headers.inspect}"
  )

  remaining = actual_headers.dup

  # Check literal slot header.
  case state.literal_pending
  in .none?
    # No header expected for literal slot.
  in .expire?
    expected = expiration_of(family.literal)
    idx = remaining.index(expected)
    assert_proof_rule(
      "the Set-Cookie headers queued after a move match the exact sets and expirations allowed for that store",
      !idx.nil?,
      "#{step_label}, missing #{expected.inspect} in #{actual_headers.inspect}"
    )
    remaining.delete_at(idx) if idx
  in .set_plain?
    expected = "#{family.literal}=#{WRAPPER_OTHER_WIRE}; path=/"
    idx = remaining.index(expected)
    assert_proof_rule(
      "the Set-Cookie headers queued after a move match the exact sets and expirations allowed for that store",
      !idx.nil?,
      "#{step_label}, missing #{expected.inspect} in #{actual_headers.inspect}"
    )
    remaining.delete_at(idx) if idx
  in .set_wrapper?
    case kind
    in .signed?
      expected = "#{family.literal}=#{signed_wire_value(family.literal, WRAPPER_PLAIN_VALUE)}; path=/"
      idx = remaining.index(expected)
      assert_proof_rule(
        "the Set-Cookie headers queued after a move match the exact sets and expirations allowed for that store",
        !idx.nil?,
        "#{step_label}, missing #{expected.inspect} in #{actual_headers.inspect}"
      )
      remaining.delete_at(idx) if idx
    in .permanent?
      prefix = "#{family.literal}=#{WRAPPER_PLAIN_WIRE}; path=/; expires="
      idx = remaining.index(&.starts_with?(prefix))
      matched_expiry = false
      if idx
        header = remaining[idx]
        if expires = HTTP.parse_time(header.byte_slice(prefix.bytesize))
          matched_expiry = expires.to_unix >= earliest_400d.to_unix && expires.to_unix <= latest_400d.to_unix
        end
        remaining.delete_at(idx)
      end
      assert_proof_rule(
        "the Set-Cookie headers queued after a move match the exact sets and expirations allowed for that store",
        matched_expiry,
        "#{step_label}, missing 400-day permanent header #{prefix}... in #{actual_headers.inspect}"
      )
    in .encrypted?
      expected = literal_wire ? "#{family.literal}=#{literal_wire}; path=/" : nil
      idx = expected ? remaining.index(expected) : nil
      decrypted_ok = false
      if idx && literal_wire
        encryptor = Amber::Support::MessageEncryptor.new(PROOF_SECRET, digest: :sha256)
        if plain_bytes = encryptor.decrypt_for(Base64.decode(literal_wire), purpose: family.literal)
          decrypted_ok = String.new(plain_bytes) == WRAPPER_PLAIN_VALUE
        end
        remaining.delete_at(idx)
      end
      assert_proof_rule(
        "the Set-Cookie headers queued after a move match the exact sets and expirations allowed for that store",
        decrypted_ok,
        "#{step_label}, missing encrypted header for #{family.literal.inspect} in #{actual_headers.inspect}"
      )
    end
  end

  # Check encoded sibling slot header when distinct.
  if family.literal != family.encoded
    case state.encoded_pending
    in .none?
      # No header expected for encoded slot.
    in .set_plain?
      expected = "#{family.encoded}=#{WRAPPER_OTHER_WIRE}; path=/"
      idx = remaining.index(expected)
      assert_proof_rule(
        "the Set-Cookie headers queued after a move match the exact sets and expirations allowed for that store",
        !idx.nil?,
        "#{step_label}, missing #{expected.inspect} in #{actual_headers.inspect}"
      )
      remaining.delete_at(idx) if idx
    in .expire?
      expected = expiration_of(family.encoded)
      idx = remaining.index(expected)
      assert_proof_rule(
        "the Set-Cookie headers queued after a move match the exact sets and expirations allowed for that store",
        !idx.nil?,
        "#{step_label}, missing #{expected.inspect} in #{actual_headers.inspect}"
      )
      remaining.delete_at(idx) if idx
    in .set_wrapper?
      assert_proof_rule(
        "wrapper stores never queue the encoded sibling wire key",
        false,
        step_label
      )
    end
  end

  assert_proof_rule(
    "the Set-Cookie headers queued after a move match the exact sets and expirations allowed for that store",
    remaining.empty?,
    "#{step_label}, unexpected extra headers=#{remaining.inspect}"
  )
end
