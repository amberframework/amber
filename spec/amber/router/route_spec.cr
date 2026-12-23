require "../../spec_helper"

module Amber
  describe Route do
    handler = ->(_context : HTTP::Server::Context) { }
    subject = Route.new("GET", "/fake/action/:id/:name", handler, :action, :web, Router::Scope.new, "FakeController")

    it "Initializes correctly with Descendant controller" do
      request = HTTP::Request.new("GET", "/?test=test")
      create_context(request)

      route = Route.new("GET", "/", handler)

      route.class.should eq Route
    end

    describe "#substitute_keys_in_path" do
      it "parses route resource params" do
        params = {"id" => "123", "name" => "John"}
        empty_hash = {} of String => String
        subject.substitute_keys_in_path(params).should eq({"/fake/action/123/John", empty_hash})
      end

      it "substitutes prefix-sharing parameter names on full identifier boundaries" do
        route = Route.new("GET", "/users/:id/items/:id_type", handler, :show, :web, Router::Scope.new, "FakeController")
        params = {"id" => "5", "id_type" => "book"}
        empty_hash = {} of String => String
        route.substitute_keys_in_path(params).should eq({"/users/5/items/book", empty_hash})
      end

      context "at the boundary: repeated placeholders, extensions, UTF-8 segments, and value injection" do
        it "replaces repeated placeholders once per pass without re-scanning substituted values" do
          route = Route.new("GET", "/café/:id/copy/:id.:format", handler, :show, :web, Router::Scope.new, "FakeController")
          params = {"id" => ":format", "format" => "json"}
          empty_hash = {} of String => String
          route.substitute_keys_in_path(params).should eq({"/café/:format/copy/:format.json", empty_hash})
        end

        it "handles nil params, empty values, start-of-string placeholders, and optional-parenthesis boundaries" do
          empty_hash = {} of String => String
          start_route = Route.new("GET", ":id/items/(:id_type)", handler, :show, :web, Router::Scope.new, "FakeController")
          start_route.substitute_keys_in_path(nil).should eq({":id/items/(:id_type)", nil})
          start_route.substitute_keys_in_path({} of String => String).should eq({":id/items/(:id_type)", empty_hash})
          start_route.substitute_keys_in_path({"id" => "", "id_type" => "book"}).should eq({"/items/(book)", empty_hash})
        end
      end

      context "just past the boundary: mid-word colon and missing parameter value" do
        it "leaves non-boundary colons and unmatched placeholders intact while preserving unused params" do
          route = Route.new("GET", "/v1/items:archive/:id/:missing", handler, :show, :web, Router::Scope.new, "FakeController")
          params = {"archive" => "yes", "id" => "5"}
          path, remaining = route.substitute_keys_in_path(params)
          path.should eq("/v1/items:archive/5/:missing")
          path.includes?("itemsyes").should be_false
          remaining.should eq({"archive" => "yes"})
        end
      end
    end

    describe "#to_json" do
      it "includes constraints key" do
        route = Route.new("GET", "/", handler, constraints: {"id" => :numeric, "slug" => :slug})
        obj = JSON.parse(route.to_json)
        obj["constraints"]["id"].should be_truthy
        obj["constraints"]["slug"].should be_truthy
      end
    end

    describe "#call" do
      context "before action" do
        it "does not execute action" do
          handler = ->(context : HTTP::Server::Context) {
            controller = FakeController.new(context)
            controller.run_before_filter(:halt_action) unless context.content
            unless context.content
              controller.halt_action
              controller.run_after_filter(:halt_action)
            end
          }

          request = HTTP::Request.new("GET", "/")
          context = create_context(request)
          route = Route.new("GET", "", handler)

          route.call(context)
          context.response.status_code.should eq 900
          context.content.should eq ""
        end
      end

      context "when redirecting" do
        it "halts request execution" do
          new_handler = ->(context : HTTP::Server::Context) {
            controller = FakeRedirectController.new(context)
            controller.run_before_filter(:redirect_action) unless context.content
            unless context.content
              controller.redirect_action
              controller.run_after_filter(:redirect_action)
            end
          }

          request = HTTP::Request.new("GET", "/")
          context = create_context(request)
          route = Route.new("GET", "", new_handler, :redirect_action)

          route.call(context)
          context.response.status_code.should eq 302
          context.content.should eq "Redirecting to /"
        end
      end
    end
  end
end

class FakeController < Amber::Controller::Base
  before_action do
    only :halt_action { halt!(900) }
  end

  def halt_action
    raise "Should not reach this action"
  end
end

class FakeRedirectController < Amber::Controller::Base
  def redirect_action
    redirect_to "/"
    ""
  end
end
