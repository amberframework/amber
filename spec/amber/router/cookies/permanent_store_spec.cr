require "../../../spec_helper"

private def permanent_cookie_pair(value : String) : String
  store = Amber::Router::Cookies::Store.new
  store.permanent.get("k").should be_nil
  store.permanent.set("k", value)
  store.permanent.get("k").should eq value
  headers = HTTP::Headers.new
  store.write(headers)
  store.has_cookies_to_write?.should be_false
  pair = headers["Set-Cookie"].partition(';')[0]
  request = HTTP::Request.new("GET", "/", HTTP::Headers{"Cookie" => pair})
  next_store = Amber::Router::Cookies::Store.build(request, store.secret)
  next_store.permanent.get("k").should eq value
  pair
end

describe Amber::Router::Cookies::PermanentStore do
  describe "#set" do
    it "keeps plain values and distinguishes spaces, literal plus signs and escapes" do
      permanent_cookie_pair("abc-123").should eq "k=abc-123"
      permanent_cookie_pair("a b").should eq "k=a+b"
      permanent_cookie_pair("+%20").should eq "k=%2B%2520"
    end

    it "round-trips separators and UTF-8 through a request" do
      permanent_cookie_pair("a;b").should eq "k=a%3Bb"
      permanent_cookie_pair("a,b").should eq "k=a%2Cb"
      permanent_cookie_pair("a\"b").should eq "k=a%22b"
      permanent_cookie_pair("a\\b").should eq "k=a%5Cb"
      permanent_cookie_pair("café").should eq "k=caf%C3%A9"
    end

    it "emits only RFC 6265 cookie-octets for every input byte" do
      (0_u8..255_u8).each do |byte|
        pair = permanent_cookie_pair(String.new(Bytes[byte]))
        wire = pair.partition('=')[2]
        wire.bytesize.should be <= 3
        wire.each_byte do |octet|
          allowed = octet == 0x21 || 0x23 <= octet <= 0x2b || 0x2d <= octet <= 0x3a ||
                    0x3c <= octet <= 0x5b || 0x5d <= octet <= 0x7e
          allowed.should be_true
        end
      end
    end

    context "at the boundary: empty through 4096 combined bytes" do
      it "distinguishes an empty value from absence and fills the encoded budget" do
        permanent_cookie_pair("").should eq "k="
        permanent_cookie_pair("x" * 4092 + "/").should eq "k=#{"x" * 4092}%2F"
      end
    end

    context "just past the boundary: 4097 combined bytes" do
      it "retains the accepted queue and its 400-day expiration on overflow" do
        store = Amber::Router::Cookies::Store.new
        value = "x" * 4092 + "/"
        earliest = Time.utc + 400.days
        store.permanent.set("k", value)
        latest = Time.utc + 400.days
        store.permanent.get("k").should eq value
        error = expect_raises(Amber::Exceptions::CookieOverflow) do
          store.permanent.set("k", value + "x")
        end
        error.message.should eq "Cookie name and encoded value exceed 4096 bytes together"
        store.permanent.get("k").should eq value
        headers = HTTP::Headers.new
        store.write(headers)
        headers.get("Set-Cookie").size.should eq 1
        field = headers["Set-Cookie"]
        prefix = "k=#{"x" * 4092}%2F; path=/; expires="
        field.should start_with(prefix)
        expires = HTTP.parse_time(field.byte_slice(prefix.bytesize)) || fail "Missing Expires"
        expires.to_unix.should be >= earliest.to_unix
        expires.to_unix.should be <= latest.to_unix
      end
    end
  end
end

private class PermanentCookieRequestController < Amber::Controller::Base
  # Echoes the browser's cookie on its next request.
  def show : String
    if value = cookies.permanent.get("label")
      return value
    end
    cookies.permanent.set("label", "a b;café")
    "written"
  end
end

private def permanent_cookie_response(pipeline : Amber::Pipe::Pipeline, headers : HTTP::Headers) : String
  output = IO::Memory.new
  response = HTTP::Server::Response.new(output)
  request = HTTP::Request.new("GET", "/permanent_cookie_value", headers)
  pipeline.call(HTTP::Server::Context.new(request, response))
  response.close
  response.status_code.should eq 200
  output.to_s
end

describe "Permanent cookies on the wire" do
  it "sends a cookie-octet Set-Cookie line and reads the original on the next request" do
    Amber::Server.router.draw :permanent_cookie_value do
      get "/permanent_cookie_value", PermanentCookieRequestController, :show
    end
    pipeline = Amber::Pipe::Pipeline.new
    pipeline.build :permanent_cookie_value do
      plug Amber::Pipe::PoweredByAmber.new
    end
    pipeline.prepare_pipelines
    first = permanent_cookie_response(pipeline, HTTP::Headers.new)
    head, _, body = first.partition("\r\n\r\n")
    body.should contain("written")
    line = head.lines.find(&.starts_with?("Set-Cookie: label=")) || fail "Missing Set-Cookie header"
    pair = line.partition(": ")[2].partition(';')[0]
    pair.should eq "label=a+b%3Bcaf%C3%A9"
    pair.partition('=')[2].each_byte do |octet|
      allowed = octet == 0x21 || 0x23 <= octet <= 0x2b || 0x2d <= octet <= 0x3a ||
                0x3c <= octet <= 0x5b || 0x5d <= octet <= 0x7e
      allowed.should be_true
    end
    second = permanent_cookie_response(pipeline, HTTP::Headers{"Cookie" => pair})
    second.partition("\r\n\r\n")[2].should contain("a b;café")
  end

  it "preserves incomplete or invalid escapes and decodes complete escapes as bytes" do
    {"%" => "%", "%2" => "%2", "%ZZ" => "%ZZ", "%00" => "\x00", "%FF" => "\xFF"}.each do |wire, expected|
      request = HTTP::Request.new("GET", "/", HTTP::Headers{"Cookie" => "k=#{wire}"})
      store = Amber::Router::Cookies::Store.build(request, "agentc-placeholder:spec-cookie-key")
      store.get("k").should eq wire
      store.permanent.get("k").should eq expected
      store.plain_value("k").should eq expected
      store.plain_value("missing").should be_nil
      store.permanent.get("missing").should be_nil
    end
  end
end
