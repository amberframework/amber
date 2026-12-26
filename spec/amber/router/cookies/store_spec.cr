require "../../../spec_helper"

describe Amber::Router::Cookies::Store do
  describe "public signatures" do
    it "declares a type for every parameter and a return type on every public method" do
      untyped = [] of String
      {% for method in Amber::Router::Cookies::Store.methods.select { |method| method.visibility == :public && method.name != "initialize" } %}
        # A `property` setter (`name=` beside a `name` getter) returns its
        # argument and leaves its return type out; its argument type is
        # still checked below. Every other method, `[]=` and `==` included,
        # must declare a return type.
        {% property_setter = method.name.ends_with?("=") && method.name != "[]=" && method.name != "==" && Amber::Router::Cookies::Store.methods.any? { |getter| getter.name.stringify == method.name.stringify[0..-2] } %}
        {% if method.return_type.is_a?(Nop) && !property_setter %}
          untyped << {{ "#{method.name} returns an undeclared type" }}
        {% end %}
        {% for arg in method.args %}
          {% if arg.restriction.is_a?(Nop) %}
            untyped << {{ "#{method.name}(#{arg.name}) has no type" }}
          {% end %}
        {% end %}
      {% end %}
      {% for method in Amber::Router::Cookies::Store.class.methods.select { |method| method.visibility == :public } %}
        {% for arg in method.args %}
          {% if arg.restriction.is_a?(Nop) %}
            untyped << {{ "self.#{method.name}(#{arg.name}) has no type" }}
          {% end %}
        {% end %}
      {% end %}
      untyped.should be_empty
    end

    it "yields each cookie value as a String" do
      store = Amber::Router::Cookies::Store.new
      store.set("language", "en")
      values = [] of String
      store.each { |value| values << value }
      values.should eq ["en"]
    end
  end

  describe ".from_headers" do
    it "reads every cookie in the Cookie header, by name" do
      headers = HTTP::Headers{"Cookie" => "language=en; theme=dark"}
      cookies = Amber::Router::Cookies::Store.from_headers(headers)
      cookies.transform_values(&.value).should eq({"language" => "en", "theme" => "dark"})
    end

    context "at the boundary: the same name twice" do
      it "keeps the later cookie" do
        headers = HTTP::Headers{"Cookie" => "theme=light; theme=dark"}
        Amber::Router::Cookies::Store.from_headers(headers)["theme"].value.should eq "dark"
      end
    end

    context "just past the boundary: no Cookie header" do
      it "returns no cookies" do
        Amber::Router::Cookies::Store.from_headers(HTTP::Headers.new).should be_empty
      end
    end
  end

  describe "#deleted?" do
    it "is true for a cookie this response expires" do
      store = Amber::Router::Cookies::Store.new
      store.update(Amber::Router::Cookies::Store.from_headers(HTTP::Headers{"Cookie" => "theme=dark"}))
      store.delete("theme")
      store.deleted?("theme").should be_true
    end

    context "at the boundary: deleted, then set again" do
      it "is false once the cookie is set again" do
        store = Amber::Router::Cookies::Store.new
        store.update(Amber::Router::Cookies::Store.from_headers(HTTP::Headers{"Cookie" => "theme=dark"}))
        store.delete("theme")
        store.set("theme", "light")
        store.deleted?("theme").should be_false
      end
    end

    context "just past the boundary: a cookie the request never carried" do
      it "is false, since there was nothing to expire" do
        store = Amber::Router::Cookies::Store.new
        store.delete("theme").should be_nil
        store.deleted?("theme").should be_false
      end
    end
  end

  describe "#write_cookie?" do
    it "writes a plain cookie on a plain-HTTP response" do
      Amber::Router::Cookies::Store.new(secure: false).write_cookie?(HTTP::Cookie.new("theme", "dark")).should be_true
    end

    context "at the boundary: a secure cookie over HTTPS" do
      it "writes it" do
        Amber::Router::Cookies::Store.new(secure: true).write_cookie?(HTTP::Cookie.new("theme", "dark", secure: true)).should be_true
      end
    end

    context "just past the boundary: a secure cookie over plain HTTP" do
      it "holds it back" do
        Amber::Router::Cookies::Store.new(secure: false).write_cookie?(HTTP::Cookie.new("theme", "dark", secure: true)).should be_false
      end
    end
  end

  describe ".build" do
    it "declares an HTTP::Request and a String secret, and returns a Store" do
      signature = {{ Amber::Router::Cookies::Store.class.methods.find { |method| method.name == "build" }.args.map(&.restriction.stringify) }}
      signature.should eq ["HTTP::Request", "String"]
      {{ Amber::Router::Cookies::Store.class.methods.find { |method| method.name == "build" }.return_type.stringify }}.should eq "Store"
    end

    it "takes the host name from the request's Host header" do
      request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "example.com"})
      Amber::Router::Cookies::Store.build(request, "0" * 64).host.should eq "example.com"
    end

    context "at the boundary: a Host header with a port" do
      it "keeps the host name and drops the port" do
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "example.com:3000"})
        Amber::Router::Cookies::Store.build(request, "0" * 64).host.should eq "example.com"
      end
    end

    context "just past the boundary: no Host header" do
      it "leaves the host unset" do
        Amber::Router::Cookies::Store.build(HTTP::Request.new("GET", "/"), "0" * 64).host.should be_nil
      end
    end
  end

  describe "#plain_value" do
    it "decodes plain values and preserves literal plus signs in the raw indexer" do
      store = Amber::Router::Cookies::Store.new
      store["k"] = "a +%;café"
      store["k"].should eq "a+%2B%25%3Bcaf%C3%A9"
      store.get("k").should eq "a+%2B%25%3Bcaf%C3%A9"
      store.plain_value("k").should eq "a +%;café"
      headers = HTTP::Headers.new
      store.write(headers)
      field = headers["Set-Cookie"]
      field.should eq "k=a+%2B%25%3Bcaf%C3%A9; path=/"
      request = HTTP::Request.new("GET", "/", HTTP::Headers{"Cookie" => field.partition(';')[0]})
      Amber::Router::Cookies::Store.build(request, store.secret).plain_value("k").should eq "a +%;café"
    end

    context "at the boundary: a present empty cookie" do
      it "distinguishes the empty string from absence" do
        store = Amber::Router::Cookies::Store.new
        store["k"] = ""
        store.plain_value("k").should eq ""
        store["k"] = "%20"
        store.plain_value("k").should eq "%20"
      end
    end

    context "just past the boundary: a missing cookie" do
      it "returns nil before the write and after deletion" do
        store = Amber::Router::Cookies::Store.new
        store.plain_value("k").should be_nil
        store["k"] = "+"
        store.plain_value("k").should eq "+"
        store.delete("k")
        store.plain_value("k").should be_nil
      end
    end
  end

  describe "#set" do
    it "queues a cookie that can be read immediately" do
      jar = Amber::Router::Cookies::Store.new
      jar.set("language", "en")
      jar.get("language").should eq "en"
      jar.has_cookies_to_write?.should be_true
    end

    context "at the boundary: Amber's 4096-byte budget for the encoded name and value" do
      it "accepts the last encoded byte" do
        jar = Amber::Router::Cookies::Store.new
        jar.set("a", "x" * 4095)
        jar.get("a").should eq "x" * 4095
      end
    end

    context "just past the boundary: one extra encoded byte" do
      it "leaves the pending deletion alone" do
        jar = Amber::Router::Cookies::Store.new
        jar.set("a", "initial")
        jar.delete("a")
        jar.deleted?("a").should be_true
        expect_raises(Amber::Exceptions::CookieOverflow, "Cookie name and encoded value exceed 4096 bytes together") { jar.set("a", "x" * 4096) }
        jar.deleted?("a").should be_true
        jar.get("a").should be_nil
      end
    end
  end

  describe "#[]=" do
    it "accepts a cookie prepared by a wrapper" do
      jar = Amber::Router::Cookies::Store.new
      jar["a"] = HTTP::Cookie.new("a", "!")
      jar.get("a").should eq "!"
    end

    context "the key and the cookie's own name (#2013)" do
      it "sends the cookie under its key when the two match" do
        jar = Amber::Router::Cookies::Store.new
        jar["a"] = HTTP::Cookie.new("a", "v")
        headers = HTTP::Headers.new
        jar.write(headers)
        headers["Set-Cookie"].should eq "a=v"
        jar["a"].should eq "v"
      end

      it "refuses a cookie named differently, even only by case, and queues nothing" do
        {"b", "A"}.each do |cookie_name|
          jar = Amber::Router::Cookies::Store.new
          cookie = HTTP::Cookie.new(cookie_name, "v")
          expect_raises(ArgumentError, "Cookie name #{cookie_name.inspect} does not match its store key \"a\"") do
            jar["a"] = cookie
          end
          jar.has_cookies_to_write?.should be_false
          jar.get("a").should be_nil
        end
      end

      it "keeps the cookie already queued under the key when a mismatched one is refused" do
        jar = Amber::Router::Cookies::Store.new
        jar["a"] = HTTP::Cookie.new("a", "first")
        expect_raises(ArgumentError, %(Cookie name "b" does not match its store key "a")) do
          jar["a"] = HTTP::Cookie.new("b", "second")
        end
        headers = HTTP::Headers.new
        jar.write(headers)
        headers.get("Set-Cookie").should eq ["a=first"]
      end
    end

    context "at the boundary: a 1024-byte attribute" do
      it "retains all 1024 bytes" do
        jar = Amber::Router::Cookies::Store.new
        path = "/" + "x" * 1023
        jar["a"] = HTTP::Cookie.new("a", "ok", path: path)
        headers = HTTP::Headers.new
        jar.write(headers)
        headers["Set-Cookie"].should eq "a=ok; path=#{path}"
      end
    end

    context "just past the boundary: a 1025-byte attribute" do
      it "rejects the assignment without creating a pending field" do
        jar = Amber::Router::Cookies::Store.new
        cookie = HTTP::Cookie.new("a", "ok", path: "/" + "x" * 1024)
        expect_raises(ArgumentError, "Path exceeds 1024 bytes") { jar["a"] = cookie }
        jar.has_cookies_to_write?.should be_false
      end
    end
  end

  describe "#write" do
    it "emits exactly the queued field" do
      jar = Amber::Router::Cookies::Store.new
      headers = HTTP::Headers.new
      jar.set("a", "one")
      jar.write(headers)
      headers.get("Set-Cookie").should eq ["a=one; path=/"]
    end

    context "at the boundary: the last pending cookie" do
      it "clears the queue after writing" do
        jar = Amber::Router::Cookies::Store.new
        jar.set("a", "one")
        jar.has_cookies_to_write?.should be_true
        jar.write(HTTP::Headers.new)
        jar.has_cookies_to_write?.should be_false
      end
    end

    context "just past the boundary: a second write after the last field" do
      it "leaves the next header collection without a Set-Cookie key" do
        jar = Amber::Router::Cookies::Store.new
        jar.set("a", "one")
        jar.write(HTTP::Headers.new)
        headers = HTTP::Headers.new
        jar.write(headers)
        headers.has_key?("Set-Cookie").should be_false
        expect_raises(KeyError, %(Missing hash key: HTTP::Headers::Key(@name="Set-Cookie"))) { headers["Set-Cookie"] }
      end
    end
  end
end

describe Amber::Router::Cookies::Store do
  # RFC 6265 section 4.1.1 and docs/decisions/0024-cookies-per-response.md.
  it "replaces a pending field even when only its attributes change" do
    jar = Amber::Router::Cookies::Store.new
    jar.has_cookies_to_write?.should be_false
    jar.set("a", "one", path: "/")
    jar.has_cookies_to_write?.should be_true
    jar.set("a", "one", path: "/account")
    headers = HTTP::Headers.new
    jar.write(headers)
    headers.get("Set-Cookie").should eq ["a=one; path=/account"]
    jar.has_cookies_to_write?.should be_false
    jar.set("a", "one")
    jar.write(headers)
    headers.get("Set-Cookie").should eq ["a=one; path=/account"]
  end

  describe "#delete" do
    it "replaces a queued value with one expiration and returns the previous value" do
      jar = Amber::Router::Cookies::Store.new
      jar.set("a", "one")
      jar.delete("a").should eq "one"
      jar.deleted?("a").should be_true
      jar.get("a").should be_nil
      jar.delete("a").should be_nil
      headers = HTTP::Headers.new
      jar.write(headers)
      headers.get("Set-Cookie").size.should eq 1
      headers.get("Set-Cookie").first.should start_with("a=;")
    end

    # draft-ietf-httpbis-rfc6265bis-22 section 5.6
    context "at the boundary: 1024-byte deletion attributes" do
      it "replaces a pending assignment with one expiration" do
        jar = Amber::Router::Cookies::Store.new
        path = "/" + "p" * 1023
        domain = "d" * 1024
        jar.delete("missing").should be_nil
        jar.has_cookies_to_write?.should be_false
        jar.set("a", "one")
        jar.deleted?("a").should be_false
        jar.delete("a", path: path, domain: domain).should eq "one"
        jar.get("a").should be_nil
        jar.deleted?("a").should be_true
        headers = HTTP::Headers.new
        jar.write(headers)
        fields = headers.get("Set-Cookie")
        fields.size.should eq 1
        fields.first.should contain("path=" + path)
        fields.first.should contain("domain=" + domain)
        fields.first.should contain("expires=")
        jar.deleted?("a").should be_false
        jar.write(headers)
        headers.get("Set-Cookie").size.should eq 1
      end
    end

    context "just past the boundary: 1025-byte deletion attributes" do
      it "preserves the pending assignment after each refusal" do
        jar = Amber::Router::Cookies::Store.new
        jar.set("a", "one")
        expect_raises(ArgumentError, "Path exceeds 1024 bytes") do
          jar.delete("a", path: "/" + "p" * 1024)
        end
        jar.get("a").should eq "one"
        jar.deleted?("a").should be_false
        expect_raises(ArgumentError, "Domain exceeds 1024 bytes") do
          jar.delete("a", domain: "d" * 1025)
        end
        jar.get("a").should eq "one"
        jar.deleted?("a").should be_false
        headers = HTTP::Headers.new
        jar.write(headers)
        headers.get("Set-Cookie").should eq ["a=one; path=/"]
        jar.has_cookies_to_write?.should be_false
      end
    end
  end
end

# RFC 6265 section 5.4 sends one Cookie field; RFC 9113 section 8.2.3 lets
# HTTP/2 split it. Amber's HTTP/2 stream joins the parts with "; ".
describe "Cookie fields sent more than once" do
  it "are all read, as the one joined field is" do
    two_fields = HTTP::Headers.new
    two_fields.add("Cookie", "a=1")
    two_fields.add("Cookie", "b=2")
    two_fields.get("Cookie").should eq ["a=1", "b=2"]

    {two_fields, HTTP::Headers{"Cookie" => "a=1; b=2"}}.each do |headers|
      cookies = Amber::Router::Cookies::Store.from_headers(headers)
      cookies.transform_values(&.value).should eq({"a" => "1", "b" => "2"})
    end
  end

  it "give the later value of a repeated name, as the one joined field does" do
    two_fields = HTTP::Headers.new
    two_fields.add("Cookie", "a=1; b=2")
    two_fields.add("Cookie", "a=3")

    {two_fields, HTTP::Headers{"Cookie" => "a=1; b=2; a=3"}}.each do |headers|
      cookies = Amber::Router::Cookies::Store.from_headers(headers)
      cookies.transform_values(&.value).should eq({"a" => "3", "b" => "2"})
    end
  end
end

describe "a percent-encoded cookie value" do
  {
    "%2520" => "%20",
    "%20"   => " ",
    ""      => "",
  }.each do |sent_value, value|
    it "is decoded once: #{sent_value.inspect} reads as #{value.inspect}, and the raw value stays" do
      request = HTTP::Request.new("GET", "/", HTTP::Headers{"Cookie" => "k=#{sent_value}"})
      store = Amber::Router::Cookies::Store.build(request, "agentc-placeholder:spec-cookie-key")
      store.plain_value("k").should eq value
      store.permanent.get("k").should eq value
      store["k"].should eq sent_value
    end
  end

  it "is nil from both readers when the cookie is missing" do
    request = HTTP::Request.new("GET", "/", HTTP::Headers{"Cookie" => "other=%2520"})
    store = Amber::Router::Cookies::Store.build(request, "agentc-placeholder:spec-cookie-key")
    store.plain_value("k").should be_nil
    store.permanent.get("k").should be_nil
    store["k"].should be_nil
  end
end
