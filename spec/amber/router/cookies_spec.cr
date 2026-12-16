require "../../spec_helper"

module Amber::Router
  describe Cookies::Store do
    it "sets a cookie" do
      cookies = new_cookie_store

      cookies.set "user_name", "david"

      cookie_header(cookies).should eq "user_name=david; path=/"
    end

    it "reads a cookie" do
      cookies = new_cookie_store

      cookies.set "user_name", "Jamie"

      cookies["user_name"].should eq "Jamie"
    end

    it "sets a permanent cookie" do
      cookies = new_cookie_store

      cookies.set "user_name", "Jamie"

      # draft-ietf-httpbis-rfc6265bis-22 section 5.5 recommends the 400-day maximum Amber uses.
      earliest = Time.utc + 400.days
      cookies.permanent.set "user_name", "Jamie"
      latest = Time.utc + 400.days
      header = cookie_header(cookies)
      prefix = "user_name=Jamie; path=/; expires="
      header.should start_with(prefix)
      expires = HTTP.parse_time(header.byte_slice(prefix.bytesize, header.bytesize - prefix.bytesize)) || raise "missing Expires"
      expires.to_unix.should be >= earliest.to_unix
      expires.to_unix.should be <= latest.to_unix
    end

    it "reads a permanent cookie" do
      cookies = new_cookie_store

      cookies.permanent.set "user_name", "Jamie"

      cookies.permanent["user_name"].should eq "Jamie"
    end

    it "sets a cookie with escapable characters" do
      cookies = new_cookie_store

      cookies.set "that & guy", "foo & bar => baz"

      cookie_header(cookies).should eq "that+%26+guy=foo+%26+bar+%3D%3E+baz; path=/"
    end

    it "sets the cookie with expiration" do
      cookies = new_cookie_store

      expiry_time = Time.local(2017, 6, 7, 9)

      cookies.set "user_name", "david", expires: expiry_time

      cookie_header(cookies).should eq "user_name=david; path=/; expires=#{HTTP.format_time(expiry_time)}"
    end

    it "sets the cookie with http_only" do
      cookies = new_cookie_store

      cookies.set "user_name", "david", http_only: true

      cookie_header(cookies).should eq "user_name=david; path=/; HttpOnly"
    end

    it "sets the cookie with secure if the jar is secure" do
      cookies = new_cookie_store
      cookies.secure = true

      cookies.set "user_name", "david", secure: true

      cookie_header(cookies).should eq "user_name=david; path=/; Secure"
    end

    it "does not set the cookie with secure if the jar is insecure" do
      cookies = new_cookie_store
      cookies.secure = false

      cookies.set "user_name", "david", secure: true

      cookie_header(cookies).should eq ""
    end

    it "sets the insecure cookie with if the jar is secure" do
      cookies = new_cookie_store
      cookies.secure = true

      cookies.set "user_name", "david", secure: false

      cookie_header(cookies).should eq "user_name=david; path=/"
    end

    it "sets multiple cookies" do
      cookies = new_cookie_store

      expiry_time = Time.local(2017, 6, 7, 9)
      cookies.set "user_name", "david", expires: expiry_time
      cookies.set "login", "XJ-122"

      cookies.size.should eq 2
      cookie_header(cookies).should eq "user_name=david; path=/; expires=#{HTTP.format_time(expiry_time)},login=XJ-122; path=/"
    end

    context "encrypted cookies" do
      it "sets an encrypted cookie" do
        cookies = new_cookie_store
        cookies.encrypted.set "user_name", "david"

        cookie_header(cookies).should_not eq "user_name=david; path=/"
      end

      it "gets an encrypted cookie" do
        cookies = new_cookie_store
        cookies.encrypted.set "user_name", "david"

        cookies.encrypted["user_name"].should eq "david"
      end

      it "returns nil for tampered cookie signature" do
        cookies = new_cookie_store
        cookie = HTTP::Cookie::Parser.parse_cookies("user_name=LByguEoiSsJqc1iG%2FPrIujkr5ha0yUi%2Fng2fT4XSX3I%3D--tampered; path=/").first

        cookies[cookie.name] = cookie

        cookies.encrypted["user_name"].should be_nil
      end

      it "returns nil for tampered cookie value" do
        cookies = new_cookie_store(HTTP::Headers{"Cookie" => "user_name=tampered%3D%3D--cead74d6b7a64512a499fef31483fd21d9e89b85378a3eaa440c7ac7f9cd6b94;"})

        cookies.encrypted["user_name"].should be_nil
      end

      it "ignores unset encrypted cookies" do
        cookies = new_cookie_store

        cookies.encrypted["invalid"].should eq nil
      end
    end

    context "signed cookies" do
      it "sets a cookie" do
        cookies = new_cookie_store
        cookies.signed.set "user_name", "david"

        cookie_header(cookies).should_not eq "user_name=david; path=/"
      end

      it "gets a cookie" do
        cookies = new_cookie_store
        cookies.signed.set "user_name", "david"

        cookies.signed["user_name"].should eq "david"
      end

      it "returns nil for tampered cookie signature" do
        cookies = new_cookie_store
        cookie = HTTP::Cookie::Parser.parse_cookies("user_name=ZGF2aWQ%3D--tampered; path=/").first

        cookies[cookie.name] = cookie

        cookies.signed["user_name"].should be_nil
      end

      it "returns nil for tampered cookie value" do
        cookies = new_cookie_store(HTTP::Headers{"Cookie" => "user_name=tampered%3D%3D--cead74d6b7a64512a499fef31483fd21d9e89b85378a3eaa440c7ac7f9cd6b94;"})

        cookies.signed["user_name"].should be_nil
      end

      it "returns nil for cookie without signature" do
        cookies = new_cookie_store
        cookie = HTTP::Cookie::Parser.parse_cookies("user_name=ZGF2aWQ%3D; path=/").first

        cookies[cookie.name] = cookie

        cookies.signed["user_name"].should be_nil
      end

      it "ignores unset encrypted cookies" do
        cookies = new_cookie_store

        cookies.signed["invalid"].should eq nil
      end
    end

    it "raises cookie overflow error" do
      cookies = new_cookie_store

      expect_raises(Exceptions::CookieOverflow, "Cookie name and encoded value exceed 4096 bytes together") do
        cookies.encrypted["user_name"] = "long" * 2000
      end
    end

    it "deletes a cookie" do
      cookies = new_cookie_store(HTTP::Headers{"Cookie" => "user_name=david"})

      cookies["user_name"].should eq "david"

      cookies.delete "user_name"

      cookie_header(cookies).should eq "user_name=; path=/; expires=Thu, 01 Jan 1970 00:00:00 GMT"
    end

    it "allow deleting a nonexistent cookie" do
      cookies = new_cookie_store

      cookies.delete "invalid"
    end

    it "returns true if the cookie is delete" do
      cookies = new_cookie_store(HTTP::Headers{"Cookie" => "user_name=david"})

      cookies.delete "user_name"

      cookies.deleted?("user_name").should eq true
    end
  end
end

# draft-ietf-httpbis-rfc6265bis-22 section 5.6 step 5: a browser ignores a
# cookie whose name and value together exceed 4096 octets. Amber bounds the
# encoded name plus the sent value, and keeps each Set-Cookie field separate.
describe Amber::Router::Cookies::Store do
  overflow = "Cookie name and encoded value exceed 4096 bytes together"

  it "states the limit as a UInt16" do
    Amber::Router::Cookies::MAX_COOKIE_SIZE.should eq 4096_u16
    Amber::Router::Cookies::MAX_COOKIE_SIZE.should be_a UInt16
  end

  it "checks the plain value after encoding and retains the last accepted write" do
    jar = Amber::Router::Cookies::Store.new
    jar.set("a", "")
    jar.get("a").should eq ""
    jar.set("a", "x" * 4092 + "/")
    encoded = "x" * 4092 + "%2F"
    jar.get("a").should eq encoded
    expect_raises(Amber::Exceptions::CookieOverflow, overflow) { jar.set("a", "x" * 4093 + "/") }
    expect_raises(Amber::Exceptions::CookieOverflow, overflow) { jar.set("a", "x" * 4096) }
    jar.get("a").should eq encoded
    headers = HTTP::Headers.new
    jar.write(headers)
    headers.get("Set-Cookie").should eq ["a=#{encoded}; path=/"]
  end

  it "counts the cookie name: amber.session holds 4083 value bytes, and a name alone holds 4096" do
    jar = Amber::Router::Cookies::Store.new
    jar.set("amber.session", "v" * 4083)
    jar.get("amber.session").should eq "v" * 4083
    expect_raises(Amber::Exceptions::CookieOverflow, overflow) { jar.set("amber.session", "v" * 4084) }
    jar.get("amber.session").should eq "v" * 4083
    jar.set("n" * 4096, "")
    jar.get("n" * 4096).should eq ""
    expect_raises(Amber::Exceptions::CookieOverflow, overflow) { jar.set("n" * 4097, "") }
    expect_raises(Amber::Exceptions::CookieOverflow, overflow) { jar.set("n" * 4096, "v") }
    expect_raises(Amber::Exceptions::CookieOverflow, overflow) { jar["n" * 4096] = HTTP::Cookie.new("n" * 4096, "v") }
    jar.get("n" * 4096).should eq ""
  end

  it "still expires a request cookie whose name alone is past the limit" do
    long_name = "n" * 4097
    jar = Amber::Router::Cookies::Store.new
    jar.update(Amber::Router::Cookies::Store.from_headers(HTTP::Headers{"Cookie" => "#{long_name}=v"}))
    jar.delete(long_name).should eq "v"
    jar.deleted?(long_name).should be_true
    headers = HTTP::Headers.new
    jar.write(headers)
    headers.get("Set-Cookie").should eq ["#{long_name}=; path=/; expires=Thu, 01 Jan 1970 00:00:00 GMT"]
  end

  it "checks the final sizes of signed, encrypted and permanent values" do
    jar = Amber::Router::Cookies::Store.new
    jar.signed.set("a", "")
    jar.has_cookies_to_write?.should be_true
    jar.signed.set("a", "s" * 3036)
    jar.cookies["a"].bytesize.should eq 4094
    expect_raises(Amber::Exceptions::CookieOverflow, overflow) { jar.signed.set("a", "s" * 3037) }
    jar.signed.get("a").should eq "s" * 3036
    jar.encrypted.set("b", "e" * 3025)
    jar.cookies["b"].bytesize.should eq 4092
    expect_raises(Amber::Exceptions::CookieOverflow, overflow) { jar.encrypted.set("b", "e" * 3026) }
    jar.encrypted.get("b").should eq "e" * 3025
    jar.permanent.set("c", "p" * 4095)
    expect_raises(Amber::Exceptions::CookieOverflow, overflow) { jar.permanent.set("c", "p" * 4096) }
    jar.get("c").should eq "p" * 4095
    headers = HTTP::Headers.new
    jar.write(headers)
    headers.get("Set-Cookie").size.should eq 3
  end

  it "recomputes the signed and encrypted input edges for the amber.session name" do
    jar = Amber::Router::Cookies::Store.new
    jar.signed.set("amber.session", "s" * 3027)
    jar.cookies["amber.session"].bytesize.should eq 4082
    expect_raises(Amber::Exceptions::CookieOverflow, overflow) { jar.signed.set("amber.session", "s" * 3028) }
    jar.signed.get("amber.session").should eq "s" * 3027
    jar.encrypted.set("amber.session", "e" * 3016)
    jar.cookies["amber.session"].bytesize.should eq 4080
    expect_raises(Amber::Exceptions::CookieOverflow, overflow) { jar.encrypted.set("amber.session", "e" * 3017) }
    jar.encrypted.get("amber.session").should eq "e" * 3016
  end

  it "emits each name once across the 50-cookie browser minimum and drains both queues" do
    {0_u8, 1_u8, 50_u8, 51_u8}.each do |count|
      jar = Amber::Router::Cookies::Store.new
      headers = HTTP::Headers.new
      count.times { |i| jar.set("c#{i}", "v#{i}") }
      jar.write(headers)
      if count == 0
        headers.has_key?("Set-Cookie").should be_false
      else
        fields = headers.get("Set-Cookie")
        fields.size.should eq count
        count.times { |i| fields.should contain("c#{i}=v#{i}; path=/") }
      end
      jar.has_cookies_to_write?.should be_false
      jar.write(headers)
      (headers.get?("Set-Cookie") || [] of String).size.should eq count
    end

    jar = Amber::Router::Cookies::Store.new
    jar.set("a", "first")
    jar.delete("a")
    jar.deleted?("a").should be_true
    jar.set("a", "next")
    jar.deleted?("a").should be_false
    jar.set("a", "last")
    headers = HTTP::Headers.new
    jar.write(headers)
    headers.get("Set-Cookie").should eq ["a=last; path=/"]
  end

  # RFC 6265 section 4.1.1. Permanent values reach the wire verbatim.
  it "checks raw octets and wrapper names before queuing any field" do
    jar = Amber::Router::Cookies::Store.new
    {"\x1f", "\x7f"}.each do |value|
      expect_raises(IO::Error, "Invalid cookie value") { jar.permanent.set("a", value) }
    end
    expect_raises(IO::Error, "Invalid cookie name") { jar.signed.set("a b", "x") }
    expect_raises(IO::Error, "Invalid cookie name") { jar.encrypted.set("a b", "x") }
    expect_raises(IO::Error, "Invalid cookie name") { jar.permanent.set("a b", "x") }
    jar.has_cookies_to_write?.should be_false
    jar.permanent.set("a", "!")
    jar.permanent.set("b", "~")
    headers = HTTP::Headers.new
    jar.write(headers)
    fields = headers.get("Set-Cookie")
    fields.first.should start_with("a=!;")
    fields.last.should start_with("b=~;")
  end

  # draft-ietf-httpbis-rfc6265bis-22 section 5.6
  it "bounds each supplied attribute at 1024 octets and rejects unchanged-value retries" do
    jar = Amber::Router::Cookies::Store.new
    jar.set("x", "original", path: "/")
    jar.set("x", "ok", path: "/" + "p" * 1023)
    jar.set("y", "ok", domain: "d" * 1024)
    expect_raises(ArgumentError, "Path exceeds 1024 bytes") { jar.set("x", "ok", path: "/" + "p" * 1024) }
    expect_raises(ArgumentError, "Domain exceeds 1024 bytes") { jar.permanent.set("y", "bad", domain: "d" * 1025) }
    expect_raises(ArgumentError, "Path exceeds 1024 bytes") { jar.signed.set("z", "bad", path: "/" + "p" * 1024) }
    jar.get("y").should eq "ok"
    jar.get("z").should be_nil
    headers = HTTP::Headers.new
    jar.write(headers)
    fields = headers.get("Set-Cookie")
    fields.size.should eq 2
    fields.first.should contain("path=/" + "p" * 1023)
    fields.last.should contain("domain=" + "d" * 1024)
  end
end

describe Amber::Router::Cookies::Store do
  # draft-ietf-httpbis-rfc6265bis-22 section 5.6 steps 3-6
  it "bounds each extension attribute value at 1024 octets in every store" do
    jar = Amber::Router::Cookies::Store.new
    extension = "Example=" + "x" * 1024
    multi = "Partitioned; Example= " + "x" * 1024 + "\t"
    jar.set("flag", "0", extension: "Partitioned")
    jar.set("plain", "a", extension: extension, samesite: HTTP::Cookie::SameSite::Lax)
    jar.signed.set("signed", "b", extension: extension)
    jar.encrypted.set("encrypted", "c", extension: extension)
    jar.permanent.set("permanent", "d", extension: multi)
    expect_raises(ArgumentError, "Extension exceeds 1024 bytes") do
      jar.encrypted.set("encrypted", "bad", extension: extension + "x")
    end
    expect_raises(ArgumentError, "Extension exceeds 1024 bytes") do
      jar.set("plain", "bad", extension: "Partitioned; Example=" + "x" * 1025)
    end
    expect_raises(ArgumentError, "Extension exceeds 1024 bytes") do
      jar.set("plain", "bad", extension: "Example= " + "x" * 1025 + "\t")
    end
    expect_raises(ArgumentError, "Extension exceeds 1024 bytes") do
      jar.set("plain", "bad", extension: "Example=" + "x" * 1023 + "=x")
    end
    jar.get("plain").should eq "a"
    jar.encrypted.get("encrypted").should eq "c"
    headers = HTTP::Headers.new
    jar.write(headers)
    fields = headers.get("Set-Cookie")
    fields.size.should eq 5
    fields[0].should end_with("; Partitioned")
    fields[1].should contain("SameSite=Lax")
    fields[1].should end_with("; #{extension}")
    fields[2].should end_with("; #{extension}")
    fields[3].should end_with("; #{extension}")
    fields[4].should end_with("; #{multi}")
  end

  it "emits a session cookie at zero seconds and an expiry at 400 days" do
    jar = Amber::Router::Cookies::Store.new
    transient = Amber::Router::Session::CookieStore.new(jar.encrypted, "temporary", 0)
    transient.set_session
    persistent = Amber::Router::Session::CookieStore.new(jar.encrypted, "persistent", 34_560_000)
    earliest = Time.utc + 400.days
    persistent.set_session
    latest = Time.utc + 400.days
    headers = HTTP::Headers.new
    jar.write(headers)
    fields = headers.get("Set-Cookie")
    fields.size.should eq 2
    fields.first.should_not contain("expires=")
    value = fields.last.partition("expires=")[2].partition(';')[0]
    expires = HTTP.parse_time(value) || raise "missing Expires"
    expires.to_unix.should be >= earliest.to_unix
    expires.to_unix.should be <= latest.to_unix
  end
end
