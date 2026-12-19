require "../../../spec_helper"

describe Amber::Router::Cookies::SignedStore do
  describe "#get" do
    it "keeps literal plus signs and escapes separate from a plain cookie" do
      store = Amber::Router::Cookies::Store.new
      store.signed.set("protected", "a+b%20")
      store["plain"] = "a+b%20"
      store.signed.get("protected").should eq "a+b%20"
      store.plain_value("plain").should eq "a+b%20"
    end

    context "at the boundary: an empty value" do
      it "retains an empty protected value beside a permanent cookie" do
        store = Amber::Router::Cookies::Store.new
        store.signed.set("protected", "")
        store.permanent.set("plain", "a;b")
        store.signed.get("protected").should eq ""
        store.permanent.get("plain").should eq "a;b"
      end
    end

    context "just past the boundary: a missing protected value" do
      it "returns nil for an absent key or a plain replacement" do
        store = Amber::Router::Cookies::Store.new
        store.signed.get("k").should be_nil
        store.signed.set("k", "previous")
        store.signed.get("k").should eq "previous"
        store.permanent.set("k", "x;y")
        store.signed.get("k").should be_nil
        store.permanent.get("k").should eq "x;y"
      end
    end
  end
end
