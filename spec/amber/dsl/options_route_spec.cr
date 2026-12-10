require "../../spec_helper"

private class OptionsRouteController < Amber::Controller::Base
  class_getter list_of_actions_run = [] of String

  before_action do
    all { OptionsRouteController.list_of_actions_run << "before_action #{request.method}" }
  end

  def create_account
    OptionsRouteController.list_of_actions_run << "create_account #{request.method}"
    "created"
  end

  def destroy_account
    OptionsRouteController.list_of_actions_run << "destroy_account #{request.method}"
    "destroyed"
  end

  def show_account
    OptionsRouteController.list_of_actions_run << "show_account #{request.method}"
    "shown"
  end

  def describe_account
    OptionsRouteController.list_of_actions_run << "describe_account #{request.method}"
    "described"
  end
end

private def options_route_pipeline : Amber::Pipe::Pipeline
  Amber::Server.router.draw :options_route_web do
    post "/options_route/account", OptionsRouteController, :create_account
    delete "/options_route/account/:id", OptionsRouteController, :destroy_account
    get "/options_route/profile", OptionsRouteController, :show_account
    post "/options_route/profile", OptionsRouteController, :create_account
    options "/options_route/described", OptionsRouteController, :describe_account
    post "/options_route/described", OptionsRouteController, :create_account
    get "/options_route/guarded", OptionsRouteController, :show_account
    constraint(Amber::Router::Constraints::Header.new("X-Admin", "1")) do
      delete "/options_route/guarded", OptionsRouteController, :destroy_account
    end
  end
  Amber::Server.router.draw :options_route_cors do
    post "/options_route/cors/account", OptionsRouteController, :create_account
  end
  pipeline = Amber::Pipe::Pipeline.new
  pipeline.build :options_route_web do
    plug Amber::Pipe::Session.new
    plug Amber::Pipe::CSRF.new
  end
  pipeline.build :options_route_cors do
    plug Amber::Pipe::CORS.new(origins: ["https://app.example"])
    plug Amber::Pipe::Session.new
    plug Amber::Pipe::CSRF.new
  end
  pipeline.prepare_pipelines
  pipeline
end

private def answer_from(pipeline : Amber::Pipe::Pipeline, request : HTTP::Request, with_a_valid_csrf_token : Bool = false) : HTTP::Client::Response
  OptionsRouteController.list_of_actions_run.clear
  io = IO::Memory.new
  response = HTTP::Server::Response.new(io)
  context = HTTP::Server::Context.new(request, response)
  if with_a_valid_csrf_token
    context.params[Amber::Pipe::CSRF::PARAM_KEY] = Amber::Pipe::CSRF.token(context).to_s
  end
  pipeline.call(context)
  response.close
  io.rewind
  HTTP::Client::Response.from_io(io, decompress: false)
end

describe Amber::DSL::Router do
  pipeline = options_route_pipeline

  describe "an OPTIONS request with no CSRF token" do
    it "answers with Allow and runs no action on a POST-only route" do
      request = HTTP::Request.new("OPTIONS", "/options_route/account", HTTP::Headers{
        "Origin"                        => "https://elsewhere.example",
        "Access-Control-Request-Method" => "POST",
      })

      answer = answer_from(pipeline, request)

      OptionsRouteController.list_of_actions_run.should be_empty
      answer.status_code.should eq 204
      answer.headers["Allow"].should eq "POST, OPTIONS"
      answer.body.should eq ""
    end

    it "answers with Allow and runs no action on a DELETE-only route" do
      answer = answer_from(pipeline, HTTP::Request.new("OPTIONS", "/options_route/account/7"))

      OptionsRouteController.list_of_actions_run.should be_empty
      answer.status_code.should eq 204
      answer.headers["Allow"].should eq "DELETE, OPTIONS"
      answer.body.should eq ""
    end

    it "lists every method drawn for the path, the GET line's HEAD included" do
      answer = answer_from(pipeline, HTTP::Request.new("OPTIONS", "/options_route/profile"))

      OptionsRouteController.list_of_actions_run.should be_empty
      answer.status_code.should eq 204
      answer.headers["Allow"].should eq "GET, HEAD, POST, OPTIONS"
    end
  end

  describe "a method drawn in a constraint block" do
    it "is left out of Allow when the request does not meet the constraint" do
      answer = answer_from(pipeline, HTTP::Request.new("OPTIONS", "/options_route/guarded"))

      OptionsRouteController.list_of_actions_run.should be_empty
      answer.status_code.should eq 204
      answer.headers["Allow"].should eq "GET, HEAD, OPTIONS"
    end

    it "is listed in Allow when the request meets the constraint" do
      answer = answer_from(pipeline, HTTP::Request.new("OPTIONS", "/options_route/guarded", HTTP::Headers{"X-Admin" => "1"}))

      OptionsRouteController.list_of_actions_run.should be_empty
      answer.status_code.should eq 204
      answer.headers["Allow"].should eq "GET, HEAD, DELETE, OPTIONS"
    end
  end

  describe "a route drawn with options" do
    it "runs its own action, also when a post line later draws the same path" do
      answer = answer_from(pipeline, HTTP::Request.new("OPTIONS", "/options_route/described"))

      answer.status_code.should eq 200
      answer.body.should eq "described"
      OptionsRouteController.list_of_actions_run.should eq ["before_action OPTIONS", "describe_account OPTIONS"]
    end
  end

  describe "with a CORS pipe in the pipeline" do
    it "adds the CORS headers to the Allow answer and runs no action" do
      request = HTTP::Request.new("OPTIONS", "/options_route/cors/account", HTTP::Headers{"Origin" => "https://app.example"})

      answer = answer_from(pipeline, request)

      OptionsRouteController.list_of_actions_run.should be_empty
      answer.status_code.should eq 204
      answer.headers["Allow"].should eq "POST, OPTIONS"
      answer.headers["Access-Control-Allow-Origin"].should eq "https://app.example"
    end

    it "answers a preflight from the CORS pipe and runs no action" do
      request = HTTP::Request.new("OPTIONS", "/options_route/cors/account", HTTP::Headers{
        "Origin"                        => "https://app.example",
        "Access-Control-Request-Method" => "POST",
      })

      answer = answer_from(pipeline, request)

      OptionsRouteController.list_of_actions_run.should be_empty
      answer.status_code.should eq 200
      answer.headers["Access-Control-Allow-Origin"].should eq "https://app.example"
    end
  end

  describe "a POST to the same route" do
    it "is refused with the CSRF error without a token" do
      answer = answer_from(pipeline, HTTP::Request.new("POST", "/options_route/account"))

      answer.status_code.should eq 403
      answer.body.should contain "CSRF check failed."
      OptionsRouteController.list_of_actions_run.should be_empty
    end

    it "runs its action with a valid token" do
      answer = answer_from(pipeline, HTTP::Request.new("POST", "/options_route/account"), with_a_valid_csrf_token: true)

      answer.status_code.should eq 200
      answer.body.should eq "created"
      OptionsRouteController.list_of_actions_run.should eq ["before_action POST", "create_account POST"]
    end
  end
end

private def draw_with_schema_router(router : Amber::Router::Router, valve : Symbol, &)
  with Amber::DSL::SchemaRouter.new(router, valve, router.scope) yield
end

describe Amber::DSL::SchemaRouter do
  it "answers OPTIONS on a POST-only route with Allow and runs no action" do
    router = Amber::Router::Router.new
    draw_with_schema_router(router, :web) do
      post "/schema_options/account", OptionsRouteController, :create_account
    end
    OptionsRouteController.list_of_actions_run.clear
    request = HTTP::Request.new("OPTIONS", "/schema_options/account")
    context = create_context(request)

    route = router.match_by_request(request).payload?
    fail "no OPTIONS route drawn for /schema_options/account" unless route
    route.call(context)

    OptionsRouteController.list_of_actions_run.should be_empty
    context.response.status_code.should eq 204
    context.response.headers["Allow"].should eq "POST, OPTIONS"
    context.content.should eq ""
  end
end
