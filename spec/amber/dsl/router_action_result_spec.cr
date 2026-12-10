require "../../spec_helper"

class ActionResultController < Amber::Controller::Base
  def plain
    "plain body"
  end

  def number
    42
  end

  def halted
    halt!(403, "Access denied")
  end

  def halted_without_body
    halt!(204)
  end

  def redirected
    redirect_to("/search?q=1", params: {"page" => "2"})
  end
end

private def call_drawn_action(router, path)
  request = HTTP::Request.new("GET", path)
  context = create_context(request)
  route = router.match_by_request(request).payload?
  fail "no route drawn for #{path}" unless route
  route.call(context)
  context
end

describe Amber::DSL::Router do
  describe "the action's result" do
    router = Amber::Router::Router.new
    router.draw :web do
      get "/action_result/plain", ActionResultController, :plain
      get "/action_result/number", ActionResultController, :number
      get "/action_result/halted", ActionResultController, :halted
      get "/action_result/halted_without_body", ActionResultController, :halted_without_body
      get "/action_result/redirected", ActionResultController, :redirected
    end

    it "becomes the body when the action returns a String" do
      context = call_drawn_action(router, "/action_result/plain")
      context.content.should eq "plain body"
    end

    it "becomes the body as text when the action returns another value" do
      context = call_drawn_action(router, "/action_result/number")
      context.content.should eq "42"
    end

    it "leaves the body that halt! wrote in the action" do
      context = call_drawn_action(router, "/action_result/halted")
      context.response.status_code.should eq 403
      context.content.should eq "Access denied"
    end

    it "leaves the empty body that halt! wrote without one" do
      context = call_drawn_action(router, "/action_result/halted_without_body")
      context.response.status_code.should eq 204
      context.content.should eq ""
    end

    it "leaves the body that redirect_to wrote in the action" do
      context = call_drawn_action(router, "/action_result/redirected")
      context.response.status_code.should eq 302
      context.response.headers["Location"].should eq "/search?q=1&page=2"
      context.content.should eq "Redirecting to /search?q=1&page=2"
    end
  end
end
