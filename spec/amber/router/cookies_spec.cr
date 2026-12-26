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

        cookies.encrypted["invalid"].should be_nil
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

      it "ignores unset signed cookies" do
        cookies = new_cookie_store

        cookies.signed["invalid"].should be_nil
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

      cookies.deleted?("user_name").should be_true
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

  # RFC 6265 section 4.1.1. Permanent values are encoded before validation.
  it "checks wrapper names before queuing and encodes permanent value octets" do
    jar = Amber::Router::Cookies::Store.new
    expect_raises(IO::Error, "Invalid cookie name") { jar.signed.set("a b", "x") }
    expect_raises(IO::Error, "Invalid cookie name") { jar.encrypted.set("a b", "x") }
    expect_raises(IO::Error, "Invalid cookie name") { jar.permanent.set("a b", "x") }
    jar.has_cookies_to_write?.should be_false
    jar.permanent.set("a", "!\x1f\x7f")
    jar.permanent.get("a").should eq "!\x1f\x7f"
    jar.permanent.set("b", "~")
    headers = HTTP::Headers.new
    jar.write(headers)
    fields = headers.get("Set-Cookie")
    fields.first.should start_with("a=%21%1F%7F;")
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

# RFC 6265 section 4.1.1: a cookie-name is a token, so "+" is sent as it is.
describe "the cookie name a wrapper sends" do
  %w[signed encrypted permanent].each do |kind|
    {"a", "a+b"}.each do |name|
      it "is #{name.inspect}, unencoded, from the #{kind} store" do
        jar = Amber::Router::Cookies::Store.new
        cookie_store_of_kind(jar, kind).set(name, "v")
        sent_value = jar.cookies[name]
        fields = set_cookie_fields_of(jar)
        fields.size.should eq 1
        fields.first.should start_with "#{name}=#{sent_value}; path=/"
      end
    end

    {"", "a b"}.each do |name|
      it "is refused by the #{kind} store when it is #{name.inspect}, and the queue stays" do
        jar = Amber::Router::Cookies::Store.new
        jar.set("earlier", "kept")
        error = expect_raises(IO::Error, "Invalid cookie name") { cookie_store_of_kind(jar, kind).set(name, "v") }
        error.message.should eq "Invalid cookie name"
        set_cookie_fields_of(jar).should eq ["earlier=kept; path=/"]
      end
    end
  end
end

# draft-ietf-httpbis-rfc6265bis-22 section 5.6 step 5
describe "a signed or encrypted cookie at Amber's 4096-byte limit" do
  # The sealed value keeps its size, so one more byte of name crosses the limit.
  {
    {kind: "signed", value: "s" * 3036, sealed_bytesize: 4094, longest_name: "ab", refused_name: "abc"},
    {kind: "encrypted", value: "e" * 3025, sealed_bytesize: 4092, longest_name: "abcd", refused_name: "abcde"},
  }.each do |row|
    context "at the boundary: a #{row[:kind]} name and value of 4096 bytes" do
      it "is sent whole and reads back" do
        jar = Amber::Router::Cookies::Store.new
        store = cookie_store_of_kind(jar, row[:kind])
        store.set(row[:longest_name], row[:value])
        store.get(row[:longest_name]).should eq row[:value]
        fields = set_cookie_fields_of(jar)
        fields.size.should eq 1
        name, _, sealed_value = fields.first.partition("; ")[0].partition('=')
        name.should eq row[:longest_name]
        sealed_value.bytesize.should eq row[:sealed_bytesize]
        (name.bytesize + sealed_value.bytesize).should eq 4096
      end
    end

    context "just past the boundary: a #{row[:kind]} name and value of 4097 bytes" do
      it "raises CookieOverflow and keeps the cookie queued before" do
        jar = Amber::Router::Cookies::Store.new
        store = cookie_store_of_kind(jar, row[:kind])
        store.set(row[:refused_name], "original")
        original_field = "#{row[:refused_name]}=#{jar.cookies[row[:refused_name]]}; path=/"
        error = expect_raises(Amber::Exceptions::CookieOverflow, "Cookie name and encoded value exceed 4096 bytes together") do
          store.set(row[:refused_name], row[:value])
        end
        error.message.should eq "Cookie name and encoded value exceed 4096 bytes together"
        store.get(row[:refused_name]).should eq "original"
        set_cookie_fields_of(jar).should eq [original_field]
      end
    end
  end
end

# Sets the cookie `k` with *text* as its Path, Domain or extension.
private def set_with_attribute(store : Amber::Router::Cookies::Store | Amber::Router::Cookies::AbstractStore, value : String, attribute : String, text : String) : Nil
  case attribute
  when "Path"      then store.set("k", value, path: text)
  when "Domain"    then store.set("k", value, domain: text)
  when "Extension" then store.set("k", value, extension: text)
  else                  raise ArgumentError.new("No attribute #{attribute.inspect}")
  end
end

# draft-ietf-httpbis-rfc6265bis-22 section 5.6 step 6
describe "a cookie attribute at the 1024-byte limit" do
  longest_path = "/" + "p" * 1023
  longest_domain = "d" * 1024
  longest_extension = "Example=" + "x" * 1024

  %w[plain signed encrypted permanent].each do |kind|
    it "is Path=/ alone from the #{kind} store when none is given" do
      jar = Amber::Router::Cookies::Store.new
      cookie_store_of_kind(jar, kind).set("k", "v")
      set_cookie_fields_of(jar).map { |field| set_cookie_attributes(field) }.should eq [["path=/"]]
    end

    {
      {"Path", longest_path, longest_path + "p", ["path=#{longest_path}"]},
      {"Domain", longest_domain, longest_domain + "d", ["domain=#{longest_domain}", "path=/"]},
      {"Extension", longest_extension, longest_extension + "x", ["path=/", longest_extension]},
    }.each do |attribute, longest, one_byte_longer, sent_attributes|
      context "at the boundary: #{attribute} of 1024 bytes in the #{kind} store" do
        it "is sent whole" do
          jar = Amber::Router::Cookies::Store.new
          set_with_attribute(cookie_store_of_kind(jar, kind), "v", attribute, longest)
          set_cookie_fields_of(jar).map { |field| set_cookie_attributes(field) }.should eq [sent_attributes]
        end
      end

      context "just past the boundary: #{attribute} of 1025 bytes in the #{kind} store" do
        it "is refused, keeps the queued cookie and leaves the next write free" do
          jar = Amber::Router::Cookies::Store.new
          store = cookie_store_of_kind(jar, kind)
          store.set("k", "first")
          first_value = jar.cookies["k"]
          error = expect_raises(ArgumentError, "#{attribute} exceeds 1024 bytes") do
            set_with_attribute(store, "refused", attribute, one_byte_longer)
          end
          error.message.should eq "#{attribute} exceeds 1024 bytes"
          fields = set_cookie_fields_of(jar)
          fields.map(&.partition("; ")[0]).should eq ["k=#{first_value}"]
          fields.map { |field| set_cookie_attributes(field) }.should eq [["path=/"]]

          set_with_attribute(store, "second", attribute, longest)
          store.get("k").should eq "second"
          set_cookie_fields_of(jar).map { |field| set_cookie_attributes(field) }.should eq [sent_attributes]
        end
      end
    end
  end
end

# RFC 4648 section 4. The sealed bytes are "AMB2", a 24-byte nonce, the
# message and a 16-byte tag.
describe "the value encrypted.set sends" do
  {"" => 60, "a" => 60, "ab" => 64, "é;" * 100 => 460}.each do |value, sent_bytesize|
    it "is padded standard Base64 of the sealed bytes for a message of #{value.bytesize} bytes" do
      secret = "agentc-placeholder:spec-cookie-key"
      jar = Amber::Router::Cookies::Store.new(nil, secret)
      jar.encrypted.set("k", value)
      sent_pair = set_cookie_fields_of(jar).first.partition("; ")[0]
      sent_value = sent_pair.lchop("k=")
      sealed = Base64.decode(sent_value)

      sent_value.bytesize.should eq sent_bytesize
      Base64.strict_encode(sealed).should eq sent_value
      sealed.size.should eq 44 + value.bytesize
      sealed[0, 4].should eq "AMB2".to_slice

      next_request = HTTP::Request.new("GET", "/", HTTP::Headers{"Cookie" => sent_pair})
      Amber::Router::Cookies::Store.build(next_request, secret).encrypted.get("k").should eq value

      truncated = HTTP::Request.new("GET", "/", HTTP::Headers{"Cookie" => "k=#{Base64.strict_encode(sealed[0, sealed.size - 1])}"})
      Amber::Router::Cookies::Store.build(truncated, secret).encrypted.get("k").should be_nil
      Amber::Router::Cookies::Store.build(HTTP::Request.new("GET", "/"), secret).encrypted.get("k").should be_nil
    end
  end
end
