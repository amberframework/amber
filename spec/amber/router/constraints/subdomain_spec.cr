require "../../../spec_helper"

module Amber::Router::Constraints
  describe Subdomain do
    describe "#matches?" do
      it "matches when host starts with subdomain" do
        constraint = Subdomain.new("admin")
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "admin.example.com"})
        constraint.matches?(request).should be_true
      end

      it "matches with port in host header" do
        constraint = Subdomain.new("api")
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "api.example.com:3000"})
        constraint.matches?(request).should be_true
      end

      it "does not match when subdomain differs" do
        constraint = Subdomain.new("admin")
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "api.example.com"})
        constraint.matches?(request).should be_false
      end

      it "does not match when host has no subdomain" do
        constraint = Subdomain.new("admin")
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "example.com"})
        constraint.matches?(request).should be_false
      end

      # RFC 3986 §3.2.2 and RFC 9112 §5.1: case, padding, port and IPv6
      # brackets are judged as `Constraints::Host` judges them (#2005).
      context "at the boundary: one normalized host" do
        {"API.example.com", "Api.Example.Com", "api.example.com:8080", " api.example.com ", "\tapi.example.com:\t", "api.example.com:65535"}.each do |field|
          it "matches #{field.inspect}" do
            request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => field})
            Subdomain.new("api").matches?(request).should be_true
            request.headers["Host"].should eq field
          end
        end

        it "lowercases a subdomain configured in mixed case" do
          request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "api.example.com"})
          Subdomain.new("API").matches?(request).should be_true
          Subdomain.new("Web").matches?(request).should be_false
          web = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "web.example.com"})
          Subdomain.new("API").matches?(web).should be_false
        end
      end

      context "just past the boundary: a host that is not the subdomain or not valid" do
        {"apix.example.com", "web.api.example.com", "example.com", "api", "[::1]", "[::1]:443", "api.example.com:65536",
         "api.example.com:99999", "api .example.com", "api.example.com\t:443", "", " \t "}.each do |field|
          it "refuses #{field.inspect} without raising" do
            request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => field})
            Subdomain.new("api").matches?(request).should be_false
          end
        end

        {"[v1.api]", "[V1.api]:443"}.each do |field|
          it "refuses the IP literal #{field.inspect}, which has no subdomain" do
            request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => field})
            Subdomain.new("v1").matches?(request).should be_false
          end
        end

        {"127.0.0.1", "127.0.0.1:80"}.each do |field|
          it "refuses the IPv4 address #{field.inspect}, which has no subdomain" do
            request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => field})
            Subdomain.new("127").matches?(request).should be_false
          end
        end

        it "refuses a Kelvin sign, which is not the ASCII letter k" do
          headers = HTTP::Headers.new
          headers.add_field_checked_by_http2_core("Host", "\u212A.example.com")
          request = HTTP::Request.new("GET", "/", headers)
          Subdomain.new("k").matches?(request).should be_false
          Subdomain.new("\u212A").matches?(request).should be_false
        end

        it "refuses two Host fields even when the first matches" do
          headers = HTTP::Headers{"Host" => "api.example.com"}
          headers.add("Host", "api.example.com")
          request = HTTP::Request.new("GET", "/", headers)
          Subdomain.new("api").matches?(request).should be_false
        end
      end

      it "gives Host and Subdomain one answer for one mixed-case, padded, ported Host" do
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => " API.Example.com:8443\t"})
        Host.new("api.example.com").matches?(request).should be_true
        Subdomain.new("api").matches?(request).should be_true
        router = Amber::Router::Router.new
        handler = ->(_context : HTTP::Server::Context) { }
        router.add(Amber::Route.new("GET", "/by-host", handler, :host, request_constraint: Host.new("API.example.com")))
        router.add(Amber::Route.new("GET", "/by-subdomain", handler, :subdomain, request_constraint: Subdomain.new("Api")))
        {"/by-host", "/by-subdomain"}.each do |path|
          routed = HTTP::Request.new("GET", path, HTTP::Headers{"Host" => " API.Example.com:8443\t"})
          router.match_by_request(routed).found?.should be_true
        end
      end

      it "does not match when no host header" do
        constraint = Subdomain.new("admin")
        request = HTTP::Request.new("GET", "/")
        constraint.matches?(request).should be_false
      end
    end
  end
end
