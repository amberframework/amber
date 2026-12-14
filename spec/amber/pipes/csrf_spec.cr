require "../../spec_helper"

module Amber
  module Pipe
    def self.set_dir_and_env
      Dir.cd CURRENT_DIR
      Amber.env = :test
    end

    describe CSRF do
      context "when requests have HTTP methods" do
        %w[PUT POST PATCH DELETE].each do |method|
          it "raises forbidden error for #{method} request" do
            set_dir_and_env
            csrf = CSRF.new

            request = HTTP::Request.new(method, "/")

            expect_raises Exceptions::Forbidden do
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

          expect_raises Exceptions::Forbidden do
            csrf.call(context)
          end
        end

        it "raises a forbidden error for header token" do
          set_dir_and_env
          csrf = CSRF.new
          request = HTTP::Request.new("PUT", "/")
          context = create_context(request)

          context.session["csrf.token"] = "good_token"
          context.request.headers["HTTP_X_CSRF_TOKEN"] = "different_token"

          expect_raises Exceptions::Forbidden do
            csrf.call(context)
          end
        end

        it "raises a forbidden error for an invalid base64 token" do
          set_dir_and_env
          csrf = CSRF.new
          request = HTTP::Request.new("PUT", "/")
          context = create_context(request)

          context.session["csrf.token"] = "good_token"
          context.params["_csrf"] = "invalid_token"

          expect_raises Exceptions::Forbidden do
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
    end
  end
end
