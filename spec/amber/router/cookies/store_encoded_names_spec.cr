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

    store["100%"].should eq "other"
    set_cookie_headers(store).should eq [expiration_of("100%25")]
  end

  it "is no longer deleted once set again under the same name" do
    store = store_for("my+theme=dark")
    store.delete("my theme")

    store.set("my theme", "light")

    store.deleted?("my theme").should be_false
    set_cookie_headers(store).should eq ["my+theme=light; path=/"]
  end

  it "expires nothing for a name the store does not hold" do
    store = store_for("theme=dark")

    store.delete("my theme").should be_nil

    store.deleted?("my theme").should be_false
    set_cookie_headers(store).should be_empty
  end
end
