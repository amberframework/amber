require "../../spec_helper"

# HTTP method names are case-sensitive (RFC 9110, section 9.1). A request
# whose method is `delete` is not a `DELETE` request: it reaches no route,
# and the CSRF pipe lets through only the exact safe method names.
private class MethodCaseController < Amber::Controller::Base
  class_property calls = 0

  def destroy
    self.class.calls += 1
    "DELETED"
  end

  def show
    "SHOWN"
  end
end

private def method_case_pipeline : Amber::Pipe::Pipeline
  Amber::Server.router.draw :method_case do
    delete "/method_case/account", MethodCaseController, :destroy
    post "/method_case/account", MethodCaseController, :destroy
    put "/method_case/account", MethodCaseController, :destroy
    patch "/method_case/account", MethodCaseController, :destroy
    get "/method_case/account", MethodCaseController, :show
  end
  pipeline = Amber::Pipe::Pipeline.new
  pipeline.build :method_case do
    plug Amber::Pipe::Session.new
    plug Amber::Pipe::CSRF.new
  end
  pipeline.prepare_pipelines
  pipeline
end

module Amber::Pipe
  describe "routable method boundaries (RFC 9110 section 9.1)" do
    it "matches the first and last uppercase ASCII letters" do
      router = Amber::Router::Router.new
      handler = ->(_context : HTTP::Server::Context) { }
      router.add(Amber::Route.new("a", "/m", handler))
      router.add(Amber::Route.new("z", "/m", handler))
      ["A", "Z"].each do |method|
        router.match_by_request(HTTP::Request.new(method, "/m")).found?.should be_true
      end
    end

    it "answers 404 for an empty override and the characters outside A through Z" do
      pipeline = method_case_pipeline
      ["", "@", "["].each do |method|
        headers = HTTP::Headers{"X-HTTP-Method-Override" => method}
        request = HTTP::Request.new("POST", "/method_case/account", headers)
        response = create_request_and_return_io(pipeline, request)
        response.status_code.should eq 404
        response.headers["Allow"]?.should be_nil
      end
    end
  end

  describe "request method case" do
    %w[delete Delete dELETE post Post put Put patch Patch].each do |method|
      it "does not run a mutating action for the method `#{method}` sent without a CSRF token" do
        pipeline = method_case_pipeline
        MethodCaseController.calls = 0
        context = create_context(HTTP::Request.new(method, "/method_case/account"))

        pipeline.call(context)

        context.response.status_code.should eq 501
        MethodCaseController.calls.should eq 0
      end
    end

    %w[DELETE POST PUT PATCH].each do |method|
      it "still refuses `#{method}` without a CSRF token" do
        pipeline = method_case_pipeline
        MethodCaseController.calls = 0
        context = create_context(HTTP::Request.new(method, "/method_case/account"))

        pipeline.call(context)

        context.response.status_code.should eq 403
        MethodCaseController.calls.should eq 0
      end
    end

    it "does not answer `head` or `get` in lowercase as HEAD or GET" do
      pipeline = method_case_pipeline
      %w[head get Get].each do |method|
        context = create_context(HTTP::Request.new(method, "/method_case/account"))
        pipeline.call(context)
        context.response.status_code.should eq 501
      end
    end

    it "still answers GET and HEAD" do
      pipeline = method_case_pipeline
      %w[GET HEAD].each do |method|
        context = create_context(HTTP::Request.new(method, "/method_case/account"))
        pipeline.call(context)
        context.response.status_code.should eq 200
      end
    end
  end

  describe CSRF do
    %w[delete post put patch Delete PURGE Link custom].each do |method|
      it "requires a token for the method `#{method}`" do
        csrf = CSRF.new
        request = HTTP::Request.new(method, "/")

        expect_raises Amber::Exceptions::Forbidden, "CSRF check failed." do
          make_router_call(csrf, request)
        end
      end
    end

    %w[get head options trace connect].each do |method|
      it "requires a token for the method name in lowercase, `#{method}`" do
        csrf = CSRF.new
        request = HTTP::Request.new(method, "/")

        expect_raises Amber::Exceptions::Forbidden, "CSRF check failed." do
          make_router_call(csrf, request)
        end
      end
    end

    it "lets a `_method` override reach the check in uppercase" do
      csrf = CSRF.new
      request = HTTP::Request.new("POST", "/?_method=delete")

      expect_raises Amber::Exceptions::Forbidden, "CSRF check failed." do
        make_router_call(csrf, request)
      end
    end
  end
end
