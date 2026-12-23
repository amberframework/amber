require "../../../spec_helper"

describe Amber::Router::Session::AdapterSessionStore do
  describe "#[]= with nil" do
    it "deletes the key, so a signed-out visitor is not accepted" do
      cookies = Amber::Router::Cookies::Store.new
      adapter = Amber::Adapters::MemorySessionAdapter.new
      store = Amber::Router::Session::AdapterSessionStore.new(adapter, cookies, "nil.session", 0)

      store["user_id"] = "42"
      store[:user_id] = nil

      store["user_id"]?.should be_nil
      store[:user_id]?.should be_nil
      store.has_key?("user_id").should be_false
    end
  end
end
