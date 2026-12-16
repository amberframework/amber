require "../../spec_helper"

describe Amber::Router::AnswerOptionsFromRoutes do
  describe "#perform" do
    before_each do
      Amber::Server.router.draw :web do
        get "/options-vary", HelloController, :world
        constraint Amber::Router::Constraints::Accept.new("application/json") do
          post "/options-vary", HelloController, :world
        end
      end
    end

    it "varies the default Allow list when Accept is absent" do
      request = HTTP::Request.new("OPTIONS", "/options-vary")
      context = create_context(request)
      context.response.headers["Vary"]?.should be_nil
      Amber::Router::AnswerOptionsFromRoutes.new(Amber::Server.router, context).perform
      context.response.headers["Allow"].should eq "GET, HEAD, OPTIONS"
      context.response.headers["Vary"]?.should eq "Accept"
    end

    context "at the boundary: the lowest positive quality still allows POST" do
      it "merges Accept into Vary once and preserves a wildcard (RFC 9110 section 12.5.5)" do
        ["*", "Origin, aCcEpT", "Origin"].each do |prior|
          request = HTTP::Request.new("OPTIONS", "/options-vary", HTTP::Headers{"Accept" => "application/json;q=0.001"})
          context = create_context(request)
          context.response.headers["Vary"] = prior
          request.negotiated_by_accept?.should be_false
          Amber::Router::AnswerOptionsFromRoutes.new(Amber::Server.router, context).perform
          request.negotiated_by_accept?.should be_true
          context.response.headers["Allow"].should eq "GET, HEAD, POST, OPTIONS"
          context.response.headers["Vary"].should eq(prior == "Origin" ? "Origin, Accept" : prior)
        end
      end
    end

    context "just past the boundary: zero quality excludes POST" do
      it "retains the negotiation dependency when the method is refused" do
        request = HTTP::Request.new("OPTIONS", "/options-vary", HTTP::Headers{"Accept" => "application/json;q=0"})
        context = create_context(request)
        context.response.headers["Vary"] = "Origin"
        request.negotiated_by_accept?.should be_false
        Amber::Router::AnswerOptionsFromRoutes.new(Amber::Server.router, context).perform
        request.negotiated_by_accept?.should be_true
        context.response.headers["Allow"].should eq "GET, HEAD, OPTIONS"
        context.response.headers["Vary"].should eq "Origin, Accept"
      end
    end
  end
end
