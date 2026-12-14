require "../../spec_helper"

module Amber::Router
  describe HTTP::Request do
    describe "#enforce_form_body_limit" do
      it "routes the eleven-byte override as PUT" do
        request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"}, "_method=PUT")
        request.method.should eq "PUT"
      end

      context "at the boundary: a form override at the body limit" do
        it "routes an empty body as POST and an exact 2000-byte form as PUT" do
          limits = Amber::Configuration::ParamsConfig.new
          limits.max_form_body_bytes = 2_000
          headers = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"}
          HTTP::Request.new("POST", "/", headers, "").method.should eq "POST"
          body = "_method=PUT&x=" + "a" * 1_986_u16
          body.bytesize.should eq 2_000
          request = HTTP::Request.new("POST", "/", headers, body)
          request.param_budget = Amber::Router::Parsers::ParamBudget.new(limits)
          request.method.should eq "PUT"
          request.enforce_form_body_limit
        end
      end

      context "just past the boundary: a form exceeds the body limit by one byte" do
        it "skips the override and reports HTTP 400" do
          limits = Amber::Configuration::ParamsConfig.new
          limits.max_form_body_bytes = 2_000
          body = "_method=PUT&x=" + "a" * 1_987_u16
          body.bytesize.should eq 2_001
          request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"}, body)
          request.param_budget = Amber::Router::Parsers::ParamBudget.new(limits)
          request.method.should eq "POST"
          failure = expect_raises(Amber::Exceptions::ParameterLimitExceeded) { request.enforce_form_body_limit }
          failure.status_code.should eq 400
          failure.message.should eq "Request parameters exceed the max_form_body_bytes limit of 2000."
        end
      end
    end

    headers = HTTP::Headers.new

    describe "#https?" do
      it "is true when a trusted proxy sends X-Forwarded-Proto: https" do
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"X-Forwarded-Proto" => "https"})
        request.remote_address = Socket::IPAddress.new("127.0.0.1", 54_321)
        request.https?.should be_true
      end

      it "is false when an untrusted peer sends X-Forwarded-Proto: https" do
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"X-Forwarded-Proto" => "https"})
        request.remote_address = Socket::IPAddress.new("203.0.113.9", 54_321)
        request.https?.should be_false
      end

      it "is false without a forwarding header, and for HTTPS: on from any peer" do
        HTTP::Request.new("GET", "/").https?.should be_false
        HTTP::Request.new("GET", "/", HTTP::Headers{"HTTPS" => "off"}).https?.should be_false
      end

      it "is true for every request when Amber terminates TLS itself" do
        settings = Amber.settings
        original_key_file = settings.ssl_key_file
        original_cert_file = settings.ssl_cert_file
        begin
          settings.ssl_key_file = "config/ssl/server.key"
          settings.ssl_cert_file = "config/ssl/server.crt"
          HTTP::Request.new("GET", "/").https?.should be_true
        ensure
          settings.ssl_key_file = original_key_file
          settings.ssl_cert_file = original_cert_file
        end
      end
    end

    describe "#params" do
      context "when parsing query string" do
        it "returns array of values for same param key" do
          request = HTTP::Request.new("GET", "/?test=test&test=test2")
          request.params["test"].should eq "test"
          request.params.fetch_all("test").size.should eq 2
          request.params.fetch_all("test").should eq %w[test test2]
        end
      end

      context "when parsing request body" do
        context "when content-type is form url urlencoded" do
          it "returns params" do
            headers["Content-Type"] = "application/x-www-form-urlencoded"
            body = "name=John Doe"
            request = HTTP::Request.new("POST", "/", headers, body)
            request.params["name"].should eq "John Doe"
          end

          it "parses body params with charset" do
            headers["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8"
            body = Bytes[104, 101, 108, 108, 111, 61, 119, 111, 114, 108, 100]
            request = HTTP::Request.new("POST", "/", headers, body)
            request.params["hello"].should eq "world"
          end
        end

        context "when parsing multipart" do
          it "parses files from multipart forms" do
            headers["Content-Type"] = "multipart/form-data; boundary=fhhRFLCazlkA0dX"
            multipart_content = ::File.read(::File.expand_path("spec/support/sample/multipart.txt"))
            multipart_body = multipart_content.gsub("\n", "\r\n")
            request = HTTP::Request.new("POST", "/?test=example", headers, multipart_body)

            request.params.files["picture"].filename.should eq "index.html"
            request.params["title"].should eq "title field"
            request.params["_csrf"].should eq "PcCFp4oKJ1g-hZ-P7-phg0alC51pz7Pl12r0ZOncgxI"
          end
        end

        context "when parsing JSON body" do
          context "at the boundary: case-insensitive media types (RFC 9110 section 8.3.1)" do
            it "parses either spelling, including parameters" do
              ["Application/JSON", "Application/JSON; charset=utf-8"].each do |media_type|
                request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => media_type}, %({"code":"abc"}))
                request.params["code"]?.should eq "abc"
              end
            end
          end

          context "just past the boundary: a different subtype" do
            it "leaves application/jsonx unparsed" do
              request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/jsonx"}, %({"code":"abc"}))
              request.params["code"]?.should be_nil
            end
          end

          it "parses json hash" do
            headers["Content-Type"] = "application/json"
            body = %({ "test": "test", "address": { "city": "New York" }})
            request = HTTP::Request.new("POST", "/", headers, body)

            request.params["test"].should eq "test"
            request.params.json("address")["city"].should eq "New York"
          end

          it "parses json array" do
            headers["Content-Type"] = "application/json"
            body = %(["test", "test2"])
            request = HTTP::Request.new("POST", "/", headers, body)
            request.params.json("_json").should eq %w[test test2]
          end
        end

        context "when parsing route params" do
          it "parses params from route" do
            handler = ->(_context : HTTP::Server::Context) { }
            route = Route.new("GET", "/fake/action/:id/:name", handler, :action, :web, Scope.new, "FakeController")
            Amber::Server.router.add(route)
            request = HTTP::Request.new("GET", "/fake/action/123/john")
            request.params["id"].should eq "123"
            request.params["name"].should eq "john"
          end
        end
      end
    end

    describe "#method" do
      %w[PUT PATCH DELETE].each do |method|
        it "overrides form POST method to PUT, PATCH, DELETE" do
          headers[HTTP::Request::OVERRIDE_HEADER] = method
          request = HTTP::Request.new("POST", "/?test=test", headers)
          request.method.should eq method
        end

        it "takes form post over header override" do
          headers[HTTP::Request::OVERRIDE_HEADER] = "PUT"
          headers["content-type"] = "application/x-www-form-urlencoded"
          request = HTTP::Request.new("POST", "/?test=test", headers, "_method=PATCH")
          request.method.should eq "PATCH"
        end

        it "keeps ordinary JSON posts as POST" do
          headers = HTTP::Headers{"Content-Type" => "application/json"}
          request = HTTP::Request.new("POST", "/api/orders?include=items", headers, %({"quantity":2}))
          request.method.should eq "POST"
          request.method.should eq "POST"
        end

        it "uses a method override header for JSON posts" do
          headers = HTTP::Headers{
            "Content-Type"                 => "application/json",
            HTTP::Request::OVERRIDE_HEADER => "patch",
          }
          request = HTTP::Request.new("POST", "/api/orders", headers, %({"quantity":2}))
          request.method.should eq "PATCH"
        end

        it "recognizes percent-encoded query override keys" do
          request = HTTP::Request.new("POST", "/api/orders?%5Fmethod=delete")
          request.method.should eq "DELETE"
        end
      end

      it "overrides form request method only by upper case value" do
        headers["content-type"] = "application/x-www-form-urlencoded"
        request = HTTP::Request.new("POST", "/?test=test", headers, "_method=put")
        request.method.should eq "PUT"
      end
    end

    %w[PUT PATCH DELETE].each do |method|
      it "overrides form POST method to PUT, PATCH, DELETE" do
        headers["content-type"] = "application/x-www-form-urlencoded"
        request = HTTP::Request.new("POST", "/?test=test", headers, "_method=#{method}")
        request.method.should eq method
      end

      it "does not override other than PUT, PATCH, DELETE" do
        headers["content-type"] = "application/x-www-form-urlencoded"
        request = HTTP::Request.new("HEAD", "/?test=test", headers, "_method=#{method}")
        request.method.should eq "HEAD"
      end
    end

    # Regression for absolute-URI resource safety (amberframework/amber#1378 by @renich).
    # When the request resource is an absolute URI (e.g. a proxy request), port() and url()
    # must parse from the resource URI rather than falling back to Crystal's origin-form uri.
    describe "#port and #url with absolute-URI resource" do
      it "extracts port from an http absolute-URI resource" do
        request = HTTP::Request.new("GET", "http://example.com:8080/some/path")
        request.port.should eq 8080
      end

      it "extracts port from an https absolute-URI resource" do
        request = HTTP::Request.new("GET", "https://example.com:9443/api/v1")
        request.port.should eq 9443
      end

      it "returns nil port when no port is specified in absolute-URI resource" do
        request = HTTP::Request.new("GET", "http://example.com/path")
        request.port.should be_nil
      end

      it "returns a url reflecting the absolute-URI resource" do
        request = HTTP::Request.new("GET", "http://example.com:8080/some/path?foo=bar")
        request.url.should eq "http://example.com:8080/some/path?foo=bar"
      end

      it "leaves origin-form resources unchanged for port" do
        origin_request = HTTP::Request.new("GET", "/path?foo=bar")
        # No host header → port should be nil for a plain origin-form request
        origin_request.port.should be_nil
      end
    end

    describe "#port from the Host header" do
      it "reads the port after the host name" do
        HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "example.com:8080"}).port.should eq 8080
      end

      it "reads the port after a bracketed IPv6 literal" do
        HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "[::1]:3000"}).port.should eq 3000
      end

      it "finds no port in a bare IPv6 literal or a host without one" do
        HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "[::1]"}).port.should be_nil
        HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "::1"}).port.should be_nil
        HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "example.com"}).port.should be_nil
        HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "example.com:"}).port.should be_nil
      end

      it "finds no port in non-digit or out-of-range text" do
        HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "example.com:80a"}).port.should be_nil
        HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "example.com:99999999999"}).port.should be_nil
      end
    end
  end
end

describe HTTP::Request do
  describe "#keeping_constraint_check" do
    handler = ->(_context : HTTP::Server::Context) { }

    it "returns the block's value" do
      HTTP::Request.new("GET", "/").keeping_constraint_check { 42 }.should eq 42
    end

    context "at the boundary: a check recorded before the block, or none" do
      it "restores an accepted check recorded before the block" do
        router = Amber::Router::Router.new
        router.add(Amber::Route.new("GET", "/kept", handler))
        request = HTTP::Request.new("GET", "/kept")
        kept_match = router.match("GET", "/kept")
        other_match = router.match("GET", "/kept")
        request.request_constraint_accepted!(kept_match)

        request.keeping_constraint_check { request.request_constraint_rejected!(other_match) }

        request.request_constraint_accepted?(kept_match).should be_true
        request.request_constraint_rejected?(other_match).should be_false
      end

      it "leaves no check when none was recorded before the block" do
        router = Amber::Router::Router.new
        router.add(Amber::Route.new("GET", "/kept", handler))
        request = HTTP::Request.new("GET", "/kept")
        other_match = router.match("GET", "/kept")

        request.keeping_constraint_check { request.request_constraint_accepted!(other_match) }

        request.request_constraint_accepted?(other_match).should be_false
      end
    end

    context "just past the boundary: the block raises" do
      it "restores the check when the block raises" do
        router = Amber::Router::Router.new
        router.add(Amber::Route.new("GET", "/kept", handler))
        request = HTTP::Request.new("GET", "/kept")
        other_match = router.match("GET", "/kept")

        expect_raises(ArgumentError, "raised inside the block") do
          request.keeping_constraint_check do
            request.request_constraint_accepted!(other_match)
            raise ArgumentError.new("raised inside the block")
          end
        end

        request.request_constraint_accepted?(other_match).should be_false
      end
    end
  end
end
