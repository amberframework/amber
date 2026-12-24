require "../../spec_helper"
require "../../support/csrf_authority_cases"

private def csrf_request(site : String? = nil, origin : String? = nil, *,
                         host : String = "app.example", method : String = "POST",
                         with_token : Bool = true) : HTTP::Server::Context
  request = HTTP::Request.new(method, "/")
  request.headers["Host"] = host
  request.headers["Sec-Fetch-Site"] = site if site
  request.headers["Origin"] = origin if origin
  context = create_context(request)
  request.headers[Amber::Pipe::CSRF::HEADER_KEY] = Amber::Pipe::CSRF.token(context) if with_token
  context
end

private def expect_csrf_action(context : HTTP::Server::Context, *, allowed : Bool) : Nil
  pipe = Amber::Pipe::CSRF.new
  reached_action = false
  pipe.next = ->(_request : HTTP::Server::Context) do
    reached_action = true
    nil
  end
  if allowed
    pipe.call(context)
  else
    failure = expect_raises(Amber::Exceptions::Forbidden, "CSRF check failed.") { pipe.call(context) }
    failure.message.should eq "CSRF check failed."
    failure.status_code.should eq 403
  end
  reached_action.should eq allowed
end

describe Amber::Pipe::CSRF do
  describe "#call" do
    it "accepts a same-origin POST and rejects the same token from another origin" do
      context = csrf_request(origin: "http://app.example")
      expect_csrf_action(context, allowed: true)
      context.request.headers["Origin"] = "http://other.example"
      expect_csrf_action(context, allowed: false)
    end

    context "at the boundary: Fetch Metadata before the token" do
      it "requires a token on a same-origin form and rejects a cross-site submission of that form" do
        context = csrf_request("same-origin", "http://app.example", with_token: false)
        expect_csrf_action(context, allowed: false)
        context.params["_csrf"] = Amber::Pipe::CSRF.token(context)
        expect_csrf_action(context, allowed: true)
        context.request.headers["Sec-Fetch-Site"] = "cross-site"
        expect_csrf_action(context, allowed: false)
      end

      it "accepts none or same-origin with a token and refuses untrusted cross-site" do
        expect_csrf_action(csrf_request("none"), allowed: true)
        expect_csrf_action(csrf_request("none", with_token: false), allowed: false)
        expect_csrf_action(csrf_request("same-origin", "https://other.example"), allowed: true)
        expect_csrf_action(csrf_request("cross-site"), allowed: false)
      end

      it "keeps a refreshable token on refusal, spends it on acceptance and refuses replay" do
        previous = Amber::Pipe::CSRF.token_strategy
        begin
          Amber::Pipe::CSRF.token_strategy = Amber::Pipe::CSRF::RefreshableToken
          context = csrf_request("cross-site", "https://other.example")
          token = Amber::Pipe::CSRF.token(context)
          context.session["csrf.token"]?.should eq token
          expect_csrf_action(context, allowed: false)
          context.session["csrf.token"]?.should eq token
          context.request.headers["Sec-Fetch-Site"] = "same-origin"
          context.request.headers["Origin"] = "http://app.example"
          expect_csrf_action(context, allowed: true)
          context.session["csrf.token"]?.should be_nil
          expect_csrf_action(context, allowed: false)
        ensure
          Amber::Pipe::CSRF.token_strategy = previous
        end
      end

      %w[GET HEAD OPTIONS TRACE].each do |method|
        it "passes #{method} without a token while refusing the cross-site POST" do
          expect_csrf_action(csrf_request("cross-site", "https://other.example", method: method, with_token: false), allowed: true)
          expect_csrf_action(csrf_request("cross-site", "https://other.example"), allowed: false)
        end
      end
    end

    context "just past the boundary: an untrusted site" do
      it "refuses a same-site subdomain with a valid token" do
        context = csrf_request("same-site", "https://a.example")
        pipe = Amber::Pipe::CSRF.new
        reached_action = false
        pipe.next = ->(_request : HTTP::Server::Context) do
          reached_action = true
          nil
        end
        failure = expect_raises(Amber::Exceptions::Forbidden, "CSRF check failed.") { pipe.call(context) }
        failure.message.should eq "CSRF check failed."
        failure.status_code.should eq 403
        reached_action.should be_false
      end

      it "refuses empty, unknown and conflicting site fields" do
        expect_csrf_action(csrf_request(""), allowed: false)
        expect_csrf_action(csrf_request("", "http://app.example"), allowed: false)
        expect_csrf_action(csrf_request("unknown", "http://app.example"), allowed: false)
        context = csrf_request("same-origin")
        context.request.headers.add("Sec-Fetch-Site", "cross-site")
        expect_csrf_action(context, allowed: false)
      end
    end

    context "at the boundary: trusted origins" do
      it "accepts only the listed origin and still requires its token" do
        config = Amber.settings.csrf
        previous = config.trusted_origins
        begin
          config.trusted_origins = ["https://editor.example:8443", "https://[2001:0db8::1]"]
          {"cross-site", "same-site", nil}.each do |site|
            expect_csrf_action(csrf_request(site, "https://editor.example:8443"), allowed: true)
            expect_csrf_action(csrf_request(site, "https://editor.example:8443", with_token: false), allowed: false)
            expect_csrf_action(csrf_request(site, "https://editor.example:8444"), allowed: false)
            expect_csrf_action(csrf_request(site, "https://editor.example.extra:8443"), allowed: false)
            expect_csrf_action(csrf_request(site, "http://editor.example:8443"), allowed: false)
          end
          expect_csrf_action(csrf_request("cross-site", "https://[2001:db8::1]"), allowed: true)
          expect_csrf_action(csrf_request("cross-site", "https://[2001:db8::2]"), allowed: false)
          expect_csrf_action(csrf_request("cross-site"), allowed: false)
        ensure
          config.trusted_origins = previous
        end
      end
    end

    context "at the boundary: Origin without Fetch Metadata" do
      it "bounds allocation on the Origin fallback and rejects a different host" do
        context = csrf_request(origin: "http://app.example")
        pipe = Amber::Pipe::CSRF.new
        pipe.next = ->(_request : HTTP::Server::Context) { nil }
        # Measured 453–462 bytes per call on macOS. Maximum + 35% rounded up to 16 bytes (decision 0004).
        expect_allocation_under(624_u64, "CSRF same-origin POST") { pipe.call(context) }
        context.request.headers["Origin"] = "http://other.example"
        expect_csrf_action(context, allowed: false)
      end

      it "requires only the token when both headers are absent and refuses a null origin" do
        expect_csrf_action(csrf_request, allowed: true)
        expect_csrf_action(csrf_request(with_token: false), allowed: false)
        expect_csrf_action(csrf_request(origin: "null"), allowed: false)
      end

      it "compares host names case insensitively and uses the effective HTTP port" do
        expect_csrf_action(csrf_request(origin: "http://app.example", host: "APP.EXAMPLE:80"), allowed: true)
        expect_csrf_action(csrf_request(origin: "http://app.example:80"), allowed: true)
        expect_csrf_action(csrf_request(origin: "http://app.example:81"), allowed: false)
      end

      it "compares the entire bracketed IPv6 authority" do
        expect_csrf_action(csrf_request(origin: "http://[::1]:8080", host: "[::1]:8080"), allowed: true)
        expect_csrf_action(csrf_request(origin: "http://[::1]:8080", host: "[0:0:0:0:0:0:0:1]:8080"), allowed: true)
        expect_csrf_action(csrf_request(origin: "http://[::2]:8080", host: "[::1]:8080"), allowed: false)
        expect_csrf_action(csrf_request(origin: "http://[::1]:8081", host: "[::1]:8080"), allowed: false)
      end

      it "accepts HTTPS reported by a trusted proxy and disregards it from another peer" do
        context = csrf_request(origin: "https://app.example", host: "app.example:443")
        context.request.headers["X-Forwarded-Proto"] = "https"
        context.request.remote_address = Socket::IPAddress.new("127.0.0.1", 8080)
        expect_csrf_action(context, allowed: true)
        context.request.headers["Host"] = "app.example"
        expect_csrf_action(context, allowed: true)
        context.request.remote_address = Socket::IPAddress.new("192.0.2.1", 8080)
        expect_csrf_action(context, allowed: false)
        context.request.headers["Host"] = "app.example:443"
        expect_csrf_action(context, allowed: false)
      end

      it "uses only the configured proxy header family and the request Host" do
        server = Amber.settings.server
        previous = server.trusted_proxy_headers
        begin
          server.trusted_proxy_headers = "forwarded"
          context = csrf_request(origin: "https://app.example")
          context.request.remote_address = Socket::IPAddress.new("127.0.0.1", 8080)
          context.request.headers["X-Forwarded-Proto"] = "https"
          expect_csrf_action(context, allowed: false)
          context.request.headers["Forwarded"] = "proto=https;host=other.example"
          expect_csrf_action(context, allowed: true)
          context.request.headers["Origin"] = "https://other.example"
          expect_csrf_action(context, allowed: false)
        ensure
          server.trusted_proxy_headers = previous
        end
      end
    end

    context "just past the boundary: Origin without Fetch Metadata" do
      {"http://other.example:8080", "http://app.example:8081", "https://app.example:8080"}.each do |origin|
        it "refuses #{origin} when one component differs" do
          expect_csrf_action(csrf_request(origin: "http://app.example:8080", host: "app.example:8080"), allowed: true)
          expect_csrf_action(csrf_request(origin: origin, host: "app.example:8080"), allowed: false)
        end
      end

      it "requires one usable origin and a Host for the comparison" do
        context = csrf_request(origin: "http://app.example")
        context.request.headers.add("Origin", "http://app.example")
        expect_csrf_action(context, allowed: false)
        context.request.headers["Origin"] = "http://app.example"
        context.request.headers.add("Host", "app.example")
        expect_csrf_action(context, allowed: false)
        context.request.headers["Host"] = ""
        expect_csrf_action(context, allowed: false)
        context.request.headers.delete("Host")
        expect_csrf_action(context, allowed: false)
        expect_csrf_action(csrf_request(origin: ""), allowed: false)
      end
    end

    context "just past the boundary: Origin and Host characters" do
      CSRFAuthorityCases::LIST_OF_EDGES.each do |accepted, refused|
        it "accepts matching #{accepted.inspect} and refuses matching #{refused.inspect}" do
          expect_csrf_action(csrf_request(origin: "http://#{accepted}", host: accepted), allowed: true)

          # HTTP::Headers rejects some controls on assignment. Populate the
          # in-memory fields after setup to exercise the pipe itself.
          context = csrf_request
          headers = context.request.headers
          list_of_origins = ["http://#{accepted}"]
          list_of_hosts = [accepted]
          headers["Origin"] = list_of_origins
          headers["Host"] = list_of_hosts
          list_of_origins[0_u8] = "http://#{refused}"
          headers["Origin"].should eq "http://#{refused}"
          expect_csrf_action(context, allowed: false)
          list_of_hosts[0_u8] = refused
          headers["Host"].should eq refused
          expect_csrf_action(context, allowed: false)
          list_of_origins[0_u8] = "http://#{accepted}"
          expect_csrf_action(context, allowed: false)
        end
      end
    end
  end
end

module Amber
  module Pipe
    def self.set_dir_and_env
      Dir.cd CURRENT_DIR
      Amber.env = :test
    end

    describe CSRF do
      context "at the boundary: masked token length" do
        it "accepts exactly 64 decoded bytes and refuses either adjacent length" do
          previous = CSRF.token_strategy
          begin
            CSRF.token_strategy = CSRF::PersistentToken
            context = create_context(HTTP::Request.new("POST", "/"))
            masked = CSRF.token(context)
            bytes = Base64.decode(masked)
            bytes.size.should eq 64
            [bytes[0, 63], bytes + bytes[0, 1]].each do |outside|
              context.request.headers[CSRF::HEADER_KEY] = Base64.strict_encode(outside)
              failure = expect_raises(Amber::Exceptions::Forbidden, "CSRF check failed.") { CSRF.new.call(context) }
              failure.message.should eq "CSRF check failed."
              failure.status_code.should eq 403
            end
            context.request.headers[CSRF::HEADER_KEY] = masked
            CSRF.new.call(context).should be_nil
          ensure
            CSRF.token_strategy = previous
          end
        end
      end

      context "at the boundary: a refreshable token is consumed exactly once" do
        it "retains the token after near misses and spends it on the exact match" do
          previous = CSRF.token_strategy
          begin
            CSRF.token_strategy = CSRF::RefreshableToken
            context = create_context(HTTP::Request.new("POST", "/"))
            token = CSRF.token(context)
            token.bytesize.should eq 43
            [token.byte_slice(0, 42), token + "x"].each do |outside|
              context.request.headers[CSRF::HEADER_KEY] = outside
              CSRF::RefreshableToken.valid_token?(context).should be_false
              failure = expect_raises(Amber::Exceptions::Forbidden, "CSRF check failed.") { CSRF.new.call(context) }
              failure.message.should eq "CSRF check failed."
              failure.status_code.should eq 403
              CSRF.token(context).should eq token
            end
            context.request.headers[CSRF::HEADER_KEY] = token
            CSRF.new.call(context).should be_nil
            failure = expect_raises(Amber::Exceptions::Forbidden, "CSRF check failed.") { CSRF.new.call(context) }
            failure.message.should eq "CSRF check failed."
            failure.status_code.should eq 403
            CSRF.token(context).should_not eq token
          ensure
            CSRF.token_strategy = previous
          end
        end
      end

      context "when requests have HTTP methods" do
        %w[PUT POST PATCH DELETE].each do |method|
          it "raises forbidden error for #{method} request" do
            set_dir_and_env
            csrf = CSRF.new

            request = HTTP::Request.new(method, "/")

            expect_raises Exceptions::Forbidden, "CSRF check failed." do
              make_router_call(csrf, request)
            end
          end
        end
      end

      context "when requests have allowed HTTP methods" do
        %w[GET HEAD OPTIONS TRACE].each do |method|
          it "accepts requests for GET methods" do
            set_dir_and_env
            csrf = CSRF.new
            request = HTTP::Request.new(method, "/")

            response = make_router_call(csrf, request)

            response.should be_nil
          end
        end
      end

      context "CONNECT is unsafe (RFC 9110 section 9.2.1)" do
        it "requires a token and returns 403 when it is missing" do
          failure = expect_raises(Amber::Exceptions::Forbidden, "CSRF check failed.") do
            make_router_call(CSRF.new, HTTP::Request.new("CONNECT", "/"))
          end
          failure.status_code.should eq 403
        end

        it "accepts a matching token" do
          context = create_context(HTTP::Request.new("CONNECT", "/"))
          context.params[CSRF::PARAM_KEY] = CSRF.token(context)
          CSRF.new.call(context).should be_nil
        end
      end

      context "when tokens match" do
        it "accepts requests params token" do
          set_dir_and_env
          csrf = CSRF.new
          request = HTTP::Request.new("PUT", "/")
          context = create_context(request)
          token = CSRF.token(context)
          context.params[Amber::Pipe::CSRF::PARAM_KEY] = token.to_s

          result = csrf.call(context)

          result.should be_nil
        end

        it "accepts requests for header token" do
          set_dir_and_env
          csrf = CSRF.new
          request = HTTP::Request.new("PUT", "/")
          context = create_context(request)
          token = CSRF.token(context)
          context.request.headers[Amber::Pipe::CSRF::HEADER_KEY] = token.to_s

          result = csrf.call(context)

          result.should be_nil
        end
      end

      context "across requests" do
        it "is valid across request" do
          set_dir_and_env
          request = HTTP::Request.new("GET", "/")
          context = create_context(request)

          token = CSRF.token(context)
          Session.new.call(context)

          request2 = HTTP::Request.new("POST", "/?_csrf=#{token}", browser_headers_after(context.response.headers))

          context2 = create_context(request2)

          CSRF.token_strategy.valid_token?(context2).should be_true
        end
      end

      context "when tokens don't match" do
        it "raises a forbidden error for params token" do
          set_dir_and_env
          csrf = CSRF.new
          request = HTTP::Request.new("PUT", "/")
          context = create_context(request)

          context.session["csrf.token"] = "good_token"
          context.params["_csrf"] = "different_token"

          expect_raises Exceptions::Forbidden, "CSRF check failed." do
            csrf.call(context)
          end
        end

        it "accepts its own session's header token and refuses another session's and a missing one" do
          context = create_context(HTTP::Request.new("PUT", "/"))
          another = create_context(HTTP::Request.new("PUT", "/"))
          context.params[CSRF::PARAM_KEY]?.should be_nil
          context.request.headers[CSRF::HEADER_KEY] = CSRF.token(context)
          expect_csrf_action(context, allowed: true)
          another.request.headers[CSRF::HEADER_KEY] = CSRF.token(another)
          expect_csrf_action(another, allowed: true)
          context.request.headers[CSRF::HEADER_KEY] = another.request.headers[CSRF::HEADER_KEY]
          expect_csrf_action(context, allowed: false)
          context.request.headers.delete(CSRF::HEADER_KEY)
          expect_csrf_action(context, allowed: false)
        end

        it "raises a forbidden error for an invalid base64 token" do
          set_dir_and_env
          csrf = CSRF.new
          request = HTTP::Request.new("PUT", "/")
          context = create_context(request)

          context.session["csrf.token"] = "good_token"
          context.params["_csrf"] = "invalid_token"

          expect_raises Exceptions::Forbidden, "CSRF check failed." do
            csrf.call(context)
          end
        end
      end

      context "generator" do
        it "masks token for client" do
          set_dir_and_env
          request = HTTP::Request.new("GET", "/")
          context = create_context(request)

          token = CSRF.token(context)
          real_session_token = CSRF.token_strategy.real_session_token(context)

          token.should_not eq real_session_token
        end

        it "generates random tokens for client" do
          set_dir_and_env
          request = HTTP::Request.new("GET", "/")
          context = create_context(request)

          token1 = CSRF.token(context)
          token2 = CSRF.token(context)

          token1.should_not eq token2
        end
      end

      context "TokenOperations" do
        it "properly unmasks masked token" do
          set_dir_and_env
          request = HTTP::Request.new("GET", "/")
          context = create_context(request)
          decoded_token = Base64.decode(CSRF.token_strategy.real_session_token(context))

          masked = CSRF::PersistentToken::TokenOperations.mask(decoded_token)
          unmasked = CSRF::PersistentToken::TokenOperations.unmask(Base64.decode(masked))

          decoded_token.should eq unmasked
        end
      end

      context "at the boundary: one changed byte in a token of the right length" do
        it "refuses a masked token whose first or last token byte differs by one bit and accepts the original" do
          previous = CSRF.token_strategy
          begin
            CSRF.token_strategy = CSRF::PersistentToken
            context = create_context(HTTP::Request.new("POST", "/"))
            masked = CSRF.token(context)
            # The second half of the 64 bytes carries the token under its pad.
            [32, 63].each do |index|
              changed = Base64.decode(masked)
              changed[index] ^= 1_u8
              changed.size.should eq 64
              context.request.headers[CSRF::HEADER_KEY] = Base64.urlsafe_encode(changed)
              expect_csrf_action(context, allowed: false)
            end
            context.request.headers[CSRF::HEADER_KEY] = masked
            expect_csrf_action(context, allowed: true)
          ensure
            CSRF.token_strategy = previous
          end
        end

        it "refuses a refreshable token whose first or last character differs and accepts the original" do
          previous = CSRF.token_strategy
          begin
            CSRF.token_strategy = CSRF::RefreshableToken
            context = create_context(HTTP::Request.new("POST", "/"))
            token = CSRF.token(context)
            [0, 42].each do |index|
              changed = token.sub(index, token[index] == 'A' ? 'B' : 'A')
              changed.bytesize.should eq 43
              context.request.headers[CSRF::HEADER_KEY] = changed
              expect_csrf_action(context, allowed: false)
            end
            context.request.headers[CSRF::HEADER_KEY] = token
            expect_csrf_action(context, allowed: true)
          ensure
            CSRF.token_strategy = previous
          end
        end
      end
    end
  end
end

private class CSRFTokenSourceController < Amber::Controller::Base
  class_property count_of_calls : UInt8 = 0_u8

  def update : String
    self.class.count_of_calls += 1_u8
    "UPDATED"
  end
end

# One request per place a client can put `_csrf`. *cookies* carries the session.
private def csrf_request_with_param(source : Symbol, token : String, cookies : HTTP::Headers) : HTTP::Request
  headers = cookies.dup
  fields = URI::Params.encode({Amber::Pipe::CSRF::PARAM_KEY => token})
  case source
  when :route
    HTTP::Request.new("POST", "/csrf_source/route/#{token}", headers)
  when :query
    HTTP::Request.new("POST", "/csrf_source?#{fields}", headers)
  when :form
    headers["Content-Type"] = "application/x-www-form-urlencoded"
    HTTP::Request.new("POST", "/csrf_source", headers, fields)
  when :multipart
    headers["Content-Type"] = "multipart/form-data; boundary=X"
    part = "--X\r\nContent-Disposition: form-data; name=\"_csrf\"\r\n\r\n#{token}\r\n--X--\r\n"
    HTTP::Request.new("POST", "/csrf_source", headers, part)
  when :json
    headers["Content-Type"] = "application/json"
    HTTP::Request.new("POST", "/csrf_source", headers, {Amber::Pipe::CSRF::PARAM_KEY => token}.to_json)
  else
    raise ArgumentError.new("unknown token source #{source}")
  end
end

# Runs the pipe in front of the routed controller action and counts its runs.
private def expect_csrf_source(request : HTTP::Request, *, allowed : Bool) : Nil
  pipe = Amber::Pipe::CSRF.new
  pipe.next = Amber::Pipe::Controller.new
  context = create_context(request)
  CSRFTokenSourceController.count_of_calls = 0_u8
  if allowed
    pipe.call(context)
  else
    failure = expect_raises(Amber::Exceptions::Forbidden, "CSRF check failed.") { pipe.call(context) }
    failure.message.should eq "CSRF check failed."
    failure.status_code.should eq 403
  end
  CSRFTokenSourceController.count_of_calls.should eq(allowed ? 1_u8 : 0_u8)
end

# A token handed out by one request, with the cookies that carry its session.
private def issued_csrf_token : {String, HTTP::Headers}
  context = create_context(HTTP::Request.new("GET", "/"))
  token = Amber::Pipe::CSRF.token(context)
  Amber::Pipe::Session.new.call(context)
  {token, browser_headers_after(context.response.headers)}
end

describe Amber::Pipe::CSRF do
  describe "where the token is read from" do
    before_all do
      Amber::Server.router.draw :csrf_source do
        post "/csrf_source", CSRFTokenSourceController, :update
        post "/csrf_source/route/:_csrf", CSRFTokenSourceController, :update
      end
    end

    it "accepts one valid token from the route, query, form, multipart form, JSON body or header alone" do
      token, cookies = issued_csrf_token
      {:route, :query, :form, :multipart, :json}.each do |source|
        request = csrf_request_with_param(source, token, cookies)
        request.headers.has_key?("X-CSRF-TOKEN").should be_false
        expect_csrf_source(request, allowed: true)
      end

      request = HTTP::Request.new("POST", "/csrf_source", cookies.dup)
      expect_csrf_source(request, allowed: false)
      request.headers["X-CSRF-TOKEN"] = token
      expect_csrf_source(request, allowed: true)
    end

    {:route, :query, :form, :multipart, :json}.each do |source|
      it "reads the #{source} parameter before the header, whichever of the two is valid" do
        token, cookies = issued_csrf_token
        another_token, _another_cookies = issued_csrf_token

        request = csrf_request_with_param(source, another_token, cookies)
        request.headers["X-CSRF-TOKEN"] = token
        expect_csrf_source(request, allowed: false)

        request = csrf_request_with_param(source, token, cookies)
        request.headers["X-CSRF-TOKEN"] = another_token
        expect_csrf_source(request, allowed: true)
      end
    end

    it "refuses an empty parameter beside a valid header" do
      token, cookies = issued_csrf_token
      {:query, :form, :multipart, :json}.each do |source|
        request = csrf_request_with_param(source, "", cookies)
        request.headers["X-CSRF-TOKEN"] = token
        expect_csrf_source(request, allowed: false)
      end
    end
  end

  describe "the session token and its masked form" do
    it "stores 32 random bytes under csrf.token and returns the same value on a repeated read" do
      context = create_context(HTTP::Request.new("GET", "/"))
      context.session["csrf.token"]?.should be_nil

      real_token = Amber::Pipe::CSRF::PersistentToken.real_session_token(context)
      context.session["csrf.token"]?.should eq real_token
      Base64.decode(real_token).size.should eq 32

      Amber::Pipe::CSRF::PersistentToken.real_session_token(context).should eq real_token
      context.session["csrf.token"]?.should eq real_token
    end

    it "writes 43 URL-safe characters for the session and 86 followed by == for the client" do
      # One sample can lack `-` and `_`. Of 64, some carry them.
      64_u8.times do
        context = create_context(HTTP::Request.new("GET", "/"))
        masked = Amber::Pipe::CSRF::PersistentToken.token(context)
        real_token = Amber::Pipe::CSRF::PersistentToken.real_session_token(context)

        real_token.should match(/\A[A-Za-z0-9_-]{43}\z/)
        masked.should match(/\A[A-Za-z0-9_-]{86}==\z/)
        unmasked = Amber::Pipe::CSRF::PersistentToken::TokenOperations.unmask(Base64.decode(masked))
        unmasked.should eq Base64.decode(real_token)
      end
    end

    it "recovers a session token that contains both URL-safe characters" do
      list_of_bytes = {0xFB_u8, 0xFF_u8, 0xBF_u8} # `-_-_` in Base64
      real_token = Base64.urlsafe_encode(Bytes.new(32) { |index| list_of_bytes[index % 3] }, padding: false)
      real_token.should start_with "-_-_"
      context = create_context(HTTP::Request.new("GET", "/"))
      context.session["csrf.token"] = real_token

      masked = Amber::Pipe::CSRF::PersistentToken.token(context)
      unmasked = Amber::Pipe::CSRF::PersistentToken::TokenOperations.unmask(Base64.decode(masked))
      Base64.urlsafe_encode(unmasked, padding: false).should eq real_token
    end
  end
end
