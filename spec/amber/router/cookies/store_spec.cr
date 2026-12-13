require "../../../spec_helper"

describe Amber::Router::Cookies::Store do
  describe "#set" do
    it "queues a cookie that can be read immediately" do
      jar = Amber::Router::Cookies::Store.new
      jar.set("language", "en")
      jar.get("language").should eq "en"
      jar.has_cookies_to_write?.should be_true
    end

    context "at the boundary: RFC 6265 section 6.1 encoded value budget" do
      it "accepts the last encoded byte" do
        jar = Amber::Router::Cookies::Store.new
        jar.set("a", "x" * 4096)
        jar.get("a").should eq "x" * 4096
      end
    end

    context "just past the boundary: one extra encoded byte" do
      it "leaves the pending deletion alone" do
        jar = Amber::Router::Cookies::Store.new
        jar.set("a", "initial")
        jar.delete("a")
        jar.deleted?("a").should be_true
        expect_raises(Amber::Exceptions::CookieOverflow) { jar.set("a", "x" * 4097) }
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
        expect_raises(KeyError) { headers["Set-Cookie"] }
      end
    end
  end
end
