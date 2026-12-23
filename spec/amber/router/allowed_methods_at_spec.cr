require "../../spec_helper"

describe Amber::Router::Router do
  describe "#allowed_methods_at" do
    handler = ->(_context : HTTP::Server::Context) { }

    context "at the boundary: no method drawn, one method, every method" do
      it "is empty before any route is drawn" do
        Amber::Router::Router.new.allowed_methods_at("/").should be_empty
      end

      it "lists one method for a path drawn for one" do
        router = Amber::Router::Router.new
        router.add(Amber::Route.new("DELETE", "/drawn", handler))

        router.allowed_methods_at("/drawn").should eq ["DELETE"]
      end

      it "lists the standard methods in their fixed order and others after, as first drawn" do
        router = Amber::Router::Router.new
        %w(PURGE OPTIONS DELETE POST GET HEAD PATCH PUT TRACE CONNECT LINK).each do |drawn_method|
          router.add(Amber::Route.new(drawn_method, "/drawn", handler))
        end

        router.allowed_methods_at("/drawn").should eq %w(GET HEAD POST PUT PATCH DELETE OPTIONS TRACE CONNECT PURGE LINK)
      end
    end

    context "just past the boundary: a path no route is drawn for" do
      it "is empty for a path no route is drawn for" do
        router = Amber::Router::Router.new
        router.add(Amber::Route.new("POST", "/drawn", handler))

        router.allowed_methods_at("/not_drawn").should be_empty
      end
    end

    it "lists a method once when two routes draw it for the path" do
      router = Amber::Router::Router.new
      router.add(Amber::Route.new("POST", "/drawn", handler, :first))
      router.add(Amber::Route.new("POST", "/drawn", handler, :second))

      router.allowed_methods_at("/drawn").should eq ["POST"]
    end

    it "answers for a path with a route parameter and a response extension" do
      router = Amber::Router::Router.new
      router.add(Amber::Route.new("PUT", "/drawn/:id", handler))

      router.allowed_methods_at("/drawn/7.json").should eq ["PUT"]
    end

    describe "given a request" do
      first_version = Amber::Router::Constraints::Header.new("Api-Version", "1")
      second_version = Amber::Router::Constraints::Header.new("Api-Version", "2")

      it "leaves out a method whose only route rejects the request" do
        router = Amber::Router::Router.new
        router.add(Amber::Route.new("GET", "/drawn", handler))
        router.add(Amber::Route.new("DELETE", "/drawn", handler, request_constraint: first_version))

        router.allowed_methods_at("/drawn", HTTP::Request.new("OPTIONS", "/drawn")).should eq ["GET"]
      end

      it "lists a method whose route accepts the request" do
        router = Amber::Router::Router.new
        router.add(Amber::Route.new("DELETE", "/drawn", handler, request_constraint: first_version))
        request = HTTP::Request.new("OPTIONS", "/drawn", HTTP::Headers{"Api-Version" => "1"})

        router.allowed_methods_at("/drawn", request).should eq ["DELETE"]
      end

      it "lists a method when a later route on the same path accepts the request" do
        router = Amber::Router::Router.new
        router.add(Amber::Route.new("DELETE", "/drawn", handler, :first, request_constraint: first_version))
        router.add(Amber::Route.new("DELETE", "/drawn", handler, :second, request_constraint: second_version))
        request = HTTP::Request.new("OPTIONS", "/drawn", HTTP::Headers{"Api-Version" => "2"})

        router.allowed_methods_at("/drawn", request).should eq ["DELETE"]
      end

      it "leaves out a method when every route on the path rejects the request" do
        router = Amber::Router::Router.new
        router.add(Amber::Route.new("DELETE", "/drawn", handler, :first, request_constraint: first_version))
        router.add(Amber::Route.new("DELETE", "/drawn", handler, :second, request_constraint: second_version))
        request = HTTP::Request.new("OPTIONS", "/drawn", HTTP::Headers{"Api-Version" => "3"})

        router.allowed_methods_at("/drawn", request).should be_empty
      end

      it "lists the method of the route a path with a response extension falls back to" do
        router = Amber::Router::Router.new
        router.add(Amber::Route.new("GET", "/export", handler, :plain))
        router.add(Amber::Route.new("GET", "/export.json", handler, :versioned, request_constraint: first_version))
        request = HTTP::Request.new("OPTIONS", "/export.json")

        router.allowed_methods_at("/export.json", request).should eq ["GET"]
      end

      it "lists the method of a parameter route behind a host-constrained literal extension route" do
        router = Amber::Router::Router.new
        router.add(Amber::Route.new("GET", "/users/report.json", handler, :report, request_constraint: Amber::Router::Constraints::Host.new("admin.example.com")))
        router.add(Amber::Route.new("GET", "/users/:id", handler, :show))
        request = HTTP::Request.new("OPTIONS", "/users/report.json", HTTP::Headers{"Host" => "www.example.com"})

        router.allowed_methods_at("/users/report.json", request).should eq ["GET"]
      end

      it "leaves out a route with an optional extension whose constraint rejects the request" do
        router = Amber::Router::Router.new
        router.add(Amber::Route.new("GET", "/notes(.md)", handler, :notes, request_constraint: first_version))

        router.allowed_methods_at("/notes.md", HTTP::Request.new("OPTIONS", "/notes.md")).should be_empty
      end

      it "lists a route with an optional extension whose constraint accepts the request" do
        router = Amber::Router::Router.new
        router.add(Amber::Route.new("GET", "/notes(.md)", handler, :notes, request_constraint: first_version))
        request = HTTP::Request.new("OPTIONS", "/notes.md", HTTP::Headers{"Api-Version" => "1"})

        router.allowed_methods_at("/notes.md", request).should eq ["GET"]
      end

      it "leaves out the route without the extension when its own constraint rejects the request too" do
        router = Amber::Router::Router.new
        router.add(Amber::Route.new("GET", "/export", handler, :plain, request_constraint: Amber::Router::Constraints::Host.new("admin.example.com")))
        router.add(Amber::Route.new("GET", "/export.json", handler, :versioned, request_constraint: first_version))
        request = HTTP::Request.new("OPTIONS", "/export.json", HTTP::Headers{"Host" => "www.example.com"})

        router.allowed_methods_at("/export.json", request).should be_empty
      end

      it "leaves the request's recorded constraint check as it was" do
        router = Amber::Router::Router.new
        router.add(Amber::Route.new("OPTIONS", "/export.json", handler, :answering, request_constraint: first_version))
        router.add(Amber::Route.new("GET", "/export.json", handler, :versioned, request_constraint: first_version))
        request = HTTP::Request.new("OPTIONS", "/export.json", HTTP::Headers{"Api-Version" => "1"})
        answering_match = router.match("OPTIONS", "/export.json", request)

        router.allowed_methods_at("/export.json", request).should eq ["GET", "OPTIONS"]

        request.request_constraint_accepted?(answering_match).should be_true
      end
    end
  end
end
