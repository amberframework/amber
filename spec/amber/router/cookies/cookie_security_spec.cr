require "../../../spec_helper"

module Amber::Router
  describe "Cookie Security Improvements" do
    describe "SameSite Cookie Support" do
      it "sets a cookie with SameSite=Lax" do
        cookies = new_cookie_store

        cookies.set "user_name", "david", samesite: HTTP::Cookie::SameSite::Lax

        cookie_header(cookies).should contain("SameSite=Lax")
      end

      it "sets a cookie with SameSite=Strict" do
        cookies = new_cookie_store

        cookies.set "user_name", "david", samesite: HTTP::Cookie::SameSite::Strict

        cookie_header(cookies).should contain("SameSite=Strict")
      end

      it "sets a cookie with SameSite=None" do
        cookies = new_cookie_store

        cookies.set "user_name", "david", samesite: HTTP::Cookie::SameSite::None, secure: true
        cookies.secure = true

        cookie_header(cookies).should contain("SameSite=None")
      end

      it "does not include SameSite when nil" do
        cookies = new_cookie_store

        cookies.set "user_name", "david"

        cookie_header(cookies).should_not contain("SameSite")
      end

      it "sets SameSite on encrypted cookies" do
        cookies = new_cookie_store

        cookies.encrypted.set "secret_data", "value", samesite: HTTP::Cookie::SameSite::Lax

        cookie_header(cookies).should contain("SameSite=Lax")
      end

      it "sets SameSite on signed cookies" do
        cookies = new_cookie_store

        cookies.signed.set "signed_data", "value", samesite: HTTP::Cookie::SameSite::Strict

        cookie_header(cookies).should contain("SameSite=Strict")
      end

      it "sets SameSite on permanent cookies" do
        cookies = new_cookie_store

        cookies.permanent.set "perm_data", "value", samesite: HTTP::Cookie::SameSite::Lax

        cookie_header(cookies).should contain("SameSite=Lax")
      end
    end

    describe "Error Handling in Cookie Stores" do
      context "EncryptedStore" do
        it "returns nil for tampered cookie instead of empty string" do
          cookies = new_cookie_store
          cookie = HTTP::Cookie::Parser.parse_cookies("secret=tampered_value; path=/").first
          cookies[cookie.name] = cookie

          cookies.encrypted["secret"].should be_nil
        end

        it "returns nil for corrupted base64 in encrypted cookie" do
          cookies = new_cookie_store(HTTP::Headers{"Cookie" => "secret=not_valid_base64!!!"})

          cookies.encrypted["secret"].should be_nil
        end

        it "still returns nil for unset encrypted cookies" do
          cookies = new_cookie_store

          cookies.encrypted["nonexistent"].should be_nil
        end

        it "correctly round-trips encrypted values" do
          cookies = new_cookie_store
          cookies.encrypted.set "key", "my secret value"

          cookies.encrypted["key"].should eq("my secret value")
        end
      end

      context "SignedStore" do
        it "returns nil for tampered signed cookie instead of empty string" do
          cookies = new_cookie_store
          cookie = HTTP::Cookie::Parser.parse_cookies("signed=tampered--invalid_sig; path=/").first
          cookies[cookie.name] = cookie

          cookies.signed["signed"].should be_nil
        end

        it "returns nil for cookie without separator" do
          cookies = new_cookie_store
          cookie = HTTP::Cookie::Parser.parse_cookies("signed=no_separator_here; path=/").first
          cookies[cookie.name] = cookie

          cookies.signed["signed"].should be_nil
        end

        it "still returns nil for unset signed cookies" do
          cookies = new_cookie_store

          cookies.signed["nonexistent"].should be_nil
        end

        it "correctly round-trips signed values" do
          cookies = new_cookie_store
          cookies.signed.set "key", "my signed value"

          cookies.signed["key"].should eq("my signed value")
        end
      end
    end
  end
end

# draft-ietf-httpbis-rfc6265bis-22 sections 4.1.3, 4.1.2.7 and 5.7.
describe Amber::Router::Cookies::Store do
  it "rejects SameSite=None without Secure before any store changes" do
    jar = Amber::Router::Cookies::Store.new(secure: true)
    none = HTTP::Cookie::SameSite::None
    jar.set("a", "good", samesite: none, secure: true)
    jar.set("b", "lax", samesite: HTTP::Cookie::SameSite::Lax)
    jar.set("c", "default")
    message = "SameSite=None requires Secure"
    expect_raises(ArgumentError, message) { jar.set("a", "bad", samesite: none) }
    expect_raises(ArgumentError, message) { jar.signed.set("s", "bad", samesite: none) }
    expect_raises(ArgumentError, message) { jar.encrypted.set("e", "bad", samesite: none) }
    expect_raises(ArgumentError, message) { jar.permanent.set("p", "bad", samesite: none) }
    jar.get("a").should eq "good"
    headers = HTTP::Headers.new
    jar.write(headers)
    fields = headers.get("Set-Cookie")
    fields.size.should eq 3
    fields.first.should contain("SameSite=None")
    fields.first.should contain("Secure")
    fields.should contain("b=lax; path=/; SameSite=Lax")
    fields.last.should eq "c=default; path=/"
  end

  it "checks each prefix prerequisite before replacing a pending value" do
    jar = Amber::Router::Cookies::Store.new(secure: true)
    secure_error = "Invalid cookie name. Has '__Secure-' prefix, but is not secure."
    host_error = "Invalid cookie name. Does not meet '__Host-' prefix requirements of: secure: true, path: \"/\", domain: nil."
    expect_raises(ArgumentError, secure_error) { jar.set("__Secure-id", "a") }
    jar.get("__Secure-id").should be_nil
    jar.has_cookies_to_write?.should be_false
    jar.set("__Secure-id", "a", secure: true)
    jar.set("__Host-id", "b", secure: true, path: "/")
    expect_raises(ArgumentError, host_error) { jar.set("__Host-id", "c") }
    expect_raises(ArgumentError, host_error) { jar.set("__Host-id", "d", secure: true, path: "/a") }
    expect_raises(ArgumentError, host_error) { jar.set("__Host-id", "e", secure: true, domain: "example.com") }
    jar.get("__Host-id").should eq "b"
    headers = HTTP::Headers.new
    jar.write(headers)
    fields = headers.get("Set-Cookie")
    fields.size.should eq 2
    fields.first.should start_with("__Secure-id=a;")
    fields.last.should start_with("__Host-id=b;")
  end

  it "checks prefix prerequisites on a built cookie changed after construction" do
    jar = Amber::Router::Cookies::Store.new(secure: true)
    secure_error = "Invalid cookie name. Has '__Secure-' prefix, but is not secure."
    host_error = "Invalid cookie name. Does not meet '__Host-' prefix requirements of: secure: true, path: \"/\", domain: nil."
    host_cookie = HTTP::Cookie.new("__Host-id", "a", path: "/", secure: true)
    jar["__Host-id"] = host_cookie
    jar.get("__Host-id").should eq "a"
    # A change after queueing reaches only the caller's object.
    host_cookie.domain = "example.com"
    host_cookie.path = "/a"
    {-> { HTTP::Cookie.new("__Host-id", "b", path: "/", secure: true).tap { |cookie| cookie.path = "/a" } },
     -> { HTTP::Cookie.new("__Host-id", "c", path: "/", secure: true).tap { |cookie| cookie.domain = "example.com" } },
     -> { HTTP::Cookie.new("__Host-id", "d", path: "/", secure: true).tap { |cookie| cookie.secure = false } }}.each do |build|
      expect_raises(ArgumentError, host_error) { jar["__Host-id"] = build.call }
      jar.get("__Host-id").should eq "a"
    end
    secure_cookie = HTTP::Cookie.new("__Secure-id", "e", secure: true).tap { |cookie| cookie.secure = false }
    expect_raises(ArgumentError, secure_error) { jar["__Secure-id"] = secure_cookie }
    jar.get("__Secure-id").should be_nil
    headers = HTTP::Headers.new
    jar.write(headers)
    fields = headers.get("Set-Cookie")
    fields.size.should eq 1
    fields.first.should start_with("__Host-id=a;")
    fields.first.should contain("path=/")
    fields.first.should_not contain("domain=")
    fields.first.should_not contain("path=/a")
  end
end

# draft-ietf-httpbis-rfc6265bis-22 section 4.1.2.7
describe "the SameSite attribute" do
  %w[plain signed encrypted permanent].each do |kind|
    {
      "Lax"         => {HTTP::Cookie::SameSite::Lax, false, ["path=/", "SameSite=Lax"]},
      "Strict"      => {HTTP::Cookie::SameSite::Strict, false, ["path=/", "SameSite=Strict"]},
      "secure None" => {HTTP::Cookie::SameSite::None, true, ["path=/", "Secure", "SameSite=None"]},
      "absent"      => {nil, false, ["path=/"]},
    }.each do |description, (samesite, secure, sent_attributes)|
      it "is #{description} on a cookie from the #{kind} store" do
        jar = Amber::Router::Cookies::Store.new(secure: true)
        cookie_store_of_kind(jar, kind).set("k", "v", secure: secure, samesite: samesite)
        set_cookie_fields_of(jar).map { |field| set_cookie_attributes(field) }.should eq [sent_attributes]
      end
    end
  end
end
