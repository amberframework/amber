require "../../spec_helper"

describe Amber::Router::Router do
  describe "#allowed_methods_at" do
    handler = ->(_context : HTTP::Server::Context) { }

    it "is empty for a path no route is drawn for" do
      router = Amber::Router::Router.new
      router.add(Amber::Route.new("POST", "/drawn", handler))

      router.allowed_methods_at("/not_drawn").should be_empty
    end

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
  end
end
