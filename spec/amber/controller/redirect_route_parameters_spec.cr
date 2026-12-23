require "../../spec_helper"

private class RedirectRouteParametersController < Amber::Controller::Base
end

# Draws *path* and returns the `Location` that `redirect_to` gives for *params*.
private def redirect_location(path : String, params : Hash(String, String)) : String
  handler = ->(_context : HTTP::Server::Context) { }
  Amber::Server.router.add(
    Amber::Route.new("GET", path, handler, :show, :web, Amber::Router::Scope.new, "RedirectRouteParametersController")
  )
  context = create_context(HTTP::Request.new("GET", "/"))
  RedirectRouteParametersController.new(context).redirect_to(RedirectRouteParametersController, :show, params: params)
  context.response.headers["Location"]
end

describe Amber::Controller::Helpers::Redirect do
  describe "#redirect_to" do
    it "fills every parameter name the router accepts" do
      redirect_location("/redirect_names/a/:post-id", {"post-id" => "5"}).should eq "/redirect_names/a/5"
      redirect_location("/redirect_names/b/:2fa", {"2fa" => "on"}).should eq "/redirect_names/b/on"
      redirect_location("/redirect_names/c/:año", {"año" => "2026"}).should eq "/redirect_names/c/2026"
      redirect_location("/redirect_names/d/:file.name", {"file.name" => "notes"}).should eq "/redirect_names/d/notes"
    end

    it "fills several placeholders in one path segment" do
      redirect_location("/redirect_names/e/:year-:month", {"year" => "2026", "month" => "12"}).should eq "/redirect_names/e/2026-12"
      redirect_location("/redirect_names/f/:major:minor", {"major" => "2", "minor" => "0"}).should eq "/redirect_names/f/20"
    end

    it "keeps a placeholder whose name only starts with a given name" do
      redirect_location("/redirect_names/g/:id_type/:idé", {"id" => "5"}).should eq "/redirect_names/g/:id_type/:idé?id=5"
    end
  end
end
