require "../../../spec_helper"

module Amber::Router::Constraints
  describe Accept do
    describe "#matches?" do
      it "matches when Accept header contains versioned media type" do
        constraint = Accept.new("application/vnd.myapp", "v1")
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/vnd.myapp.v1+json"})
        constraint.matches?(request).should be_true
      end

      it "does not match when version differs" do
        constraint = Accept.new("application/vnd.myapp", "v1")
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/vnd.myapp.v2+json"})
        constraint.matches?(request).should be_false
      end

      it "does not match when media type differs" do
        constraint = Accept.new("application/vnd.myapp", "v1")
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/vnd.other.v1+json"})
        constraint.matches?(request).should be_false
      end

      it "does not match when Accept header is missing" do
        constraint = Accept.new("application/vnd.myapp", "v1")
        request = HTTP::Request.new("GET", "/")
        constraint.matches?(request).should be_false
      end

      it "matches with different format suffixes" do
        constraint = Accept.new("application/vnd.myapp", "v1")
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/vnd.myapp.v1+xml"})
        constraint.matches?(request).should be_true
      end

      it "matches the version it names and not a longer version that starts with it" do
        constraint = Accept.new("application/vnd.myapp", "v1")
        exact = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/vnd.myapp.v1+json"})
        longer = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/vnd.myapp.v10+json"})
        constraint.matches?(exact).should be_true
        constraint.matches?(longer).should be_false
      end

      it "matches a versioned media type with no suffix" do
        constraint = Accept.new("application/vnd.myapp", "v1")
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/vnd.myapp.v1"})
        constraint.matches?(request).should be_true
      end

      it "finds the versioned media type in a list with parameters" do
        constraint = Accept.new("application/vnd.myapp", "v2")
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "text/html, Application/VND.myapp.v2+json; q=0.9"})
        constraint.matches?(request).should be_true
      end

      describe "with a media type and no version" do
        it "is built from the media type alone" do
          constraint = Accept.new("application/json")
          request = HTTP::Request.new("GET", "/data", HTTP::Headers{"Accept" => "application/json"})
          constraint.matches?(request).should be_true
        end

        it "matches the media type it names and not a longer one that starts with it" do
          constraint = Accept.new("application/json")
          exact = HTTP::Request.new("GET", "/data", HTTP::Headers{"Accept" => "text/html, application/json;q=0.8"})
          longer = HTTP::Request.new("GET", "/data", HTTP::Headers{"Accept" => "application/jsonp"})
          constraint.matches?(exact).should be_true
          constraint.matches?(longer).should be_false
        end

        it "does not match when the Accept header is missing" do
          constraint = Accept.new("application/json")
          constraint.matches?(HTTP::Request.new("GET", "/data")).should be_false
        end
      end
    end
  end
end
