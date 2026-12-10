require "../../spec_helper"

describe Amber::Exceptions::RouteNotFound do
  describe ".method_shown_for" do
    it "names a GET request's method" do
      Amber::Exceptions::RouteNotFound.method_shown_for(HTTP::Request.new("GET", "/missing")).should eq "GET"
    end

    context "at the boundary: HEAD, answered as its GET (RFC 9110 section 9.3.2)" do
      it "names the method as GET, so the 404 page is GET's page" do
        Amber::Exceptions::RouteNotFound.method_shown_for(HTTP::Request.new("HEAD", "/missing")).should eq "GET"
        Amber::Exceptions::RouteNotFound.new(HTTP::Request.new("HEAD", "/missing")).message.should eq "The request was not found. GET - /missing"
      end
    end

    context "just past the boundary: a lowercase head, another method (RFC 9110 section 9.1)" do
      it "names the method as sent" do
        Amber::Exceptions::RouteNotFound.method_shown_for(HTTP::Request.new("head", "/missing")).should_not eq "GET"
        Amber::Exceptions::RouteNotFound.method_shown_for(HTTP::Request.new("head", "/missing")).should eq "head"
        Amber::Exceptions::RouteNotFound.new(HTTP::Request.new("POST", "/missing")).message.should eq "The request was not found. POST - /missing"
      end
    end
  end
end
