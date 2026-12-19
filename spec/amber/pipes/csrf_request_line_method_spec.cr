require "../../spec_helper"
include SessionHelper

private class OverrideController < Amber::Controller::Base
  class_property calls = 0

  def show
    self.class.calls += 1
    "SHOWN"
  end

  def predicates
    "get=#{get?} post=#{post?} put=#{put?} patch=#{patch?} delete=#{delete?} head=#{head?}"
  end
end

private def override_pipeline : Amber::Pipe::Pipeline
  Amber::Server.router.draw :csrf_override do
    get "/csrf_override/account", OverrideController, :show
    get "/csrf_override/predicates", OverrideController, :predicates
    delete "/csrf_override/predicates", OverrideController, :predicates
    patch "/csrf_override/predicates", OverrideController, :predicates
  end
  pipeline = Amber::Pipe::Pipeline.new
  pipeline.build :csrf_override do
    plug Amber::Pipe::Session.new
    plug Amber::Pipe::CSRF.new
  end
  pipeline.prepare_pipelines
  pipeline
end

module Amber::Pipe
  describe CSRF do
    describe "a POST that names another method" do
      %w(GET HEAD OPTIONS TRACE CONNECT get).each do |override|
        it "needs a token when the X-HTTP-Method-Override header names #{override}" do
          csrf = CSRF.new
          request = HTTP::Request.new("POST", "/", HTTP::Headers{"X-HTTP-Method-Override" => override})

          expect_raises Amber::Exceptions::Forbidden, "CSRF check failed." do
            make_router_call(csrf, request)
          end
        end

        it "needs a token when the `_method` parameter names #{override}" do
          csrf = CSRF.new
          request = HTTP::Request.new("POST", "/?_method=#{override}")

          expect_raises Amber::Exceptions::Forbidden, "CSRF check failed." do
            make_router_call(csrf, request)
          end
        end
      end

      it "does not reach a GET action without a token, through the pipeline" do
        pipeline = override_pipeline
        OverrideController.calls = 0
        context = create_context(HTTP::Request.new("POST", "/csrf_override/account", HTTP::Headers{"X-HTTP-Method-Override" => "GET"}))

        pipeline.call(context)

        context.response.status_code.should eq 403
        OverrideController.calls.should eq 0
      end

      it "passes with a valid token" do
        csrf = CSRF.new
        request = HTTP::Request.new("POST", "/?_method=GET")
        context = create_context(request)
        context.params[CSRF::PARAM_KEY] = CSRF.token(context).to_s

        csrf.call(context).should be_nil
      end
    end

    it "requires a token on an actual CONNECT request line (RFC 9110 section 9.2.1)" do
      failure = expect_raises(Amber::Exceptions::Forbidden, "CSRF check failed.") do
        make_router_call(CSRF.new, HTTP::Request.new("CONNECT", "/"))
      end
      failure.status_code.should eq 403
    end

    it "passes only GET, HEAD, OPTIONS and TRACE request lines without a token" do
      %w(GET HEAD OPTIONS TRACE).each do |method|
        make_router_call(CSRF.new, HTTP::Request.new(method, "/")).should be_nil
      end
    end

    describe CSRF::RefreshableToken do
      %w(signed_cookie adapter).each do |store|
        it "accepts its token once and refuses a wrong or missing one (#{store} sessions)" do
          with_session_store(store) do
            context = create_context(HTTP::Request.new("POST", "/"))
            token = CSRF::RefreshableToken.token(context)

            context.params[CSRF::PARAM_KEY] = "#{token}x"
            CSRF::RefreshableToken.valid_token?(context).should be_false

            context.params[CSRF::PARAM_KEY] = token
            CSRF::RefreshableToken.valid_token?(context).should be_true
            CSRF::RefreshableToken.valid_token?(context).should be_false

            CSRF::RefreshableToken.valid_token?(create_context(HTTP::Request.new("POST", "/"))).should be_false
          end
        end
      end
    end
  end

  describe "the request method predicates of a controller" do
    it "are true for the request's method and false for the others" do
      pipeline = override_pipeline
      context = create_context(HTTP::Request.new("GET", "/csrf_override/predicates"))
      pipeline.call(context)
      context.content.should eq "get=true post=false put=false patch=false delete=false head=false"
    end
  end

  # A method that is not an HTTP token (a space, a letter outside ASCII, no
  # characters at all) never reaches a route. Crystal 1.22 refuses to build
  # such a request (`ArgumentError`); Crystal 1.20 builds it, and then the
  # router matches no route for it.
  describe "a request method that is a token but not uppercase ASCII letters" do
    it "reaches no route when it is not an HTTP token" do
      override_pipeline
      ["GE\u{0166}", "\u{212A}GET", "GET ", ""].each do |method|
        {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
          expect_raises(ArgumentError, "Invalid HTTP method") { HTTP::Request.new(method, "/csrf_override/account") }
        {% else %}
          request = HTTP::Request.new(method, "/csrf_override/account")
          Amber::Server.router.match_by_request(request).found?.should be_false
        {% end %}
      end
    end

    it "matches no route" do
      override_pipeline
      ["get", "Get", "gET", "G-ET", "GET1", "GET!", "G.ET"].each do |method|
        request = HTTP::Request.new(method, "/csrf_override/account")
        Amber::Server.router.match_by_request(request).found?.should be_false
      end
      Amber::Server.router.match_by_request(HTTP::Request.new("GET", "/csrf_override/account")).found?.should be_true
    end

    it "is answered 501 through the pipeline" do
      pipeline = override_pipeline
      context = create_context(HTTP::Request.new("gET", "/csrf_override/account"))
      pipeline.call(context)
      context.response.status_code.should eq 501
    end
  end
end
