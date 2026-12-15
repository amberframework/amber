require "../../spec_helper"

# A request path is matched as it was written: a path with an empty segment
# (`//`) or a dot segment (`.`, `..`, `%2E`) matches no route. Before this
# change `//admin`, `/admin//` and `POST //admin//users` matched the
# `/admin` routes, and a glob captured `a//b` as `a/b`.

EMPTY_SEGMENT_HITS = [] of String

class EmptySegmentAdminController < Amber::Controller::Base
  before_action do
    only [:secret] { halt!(403, "filter ran") if request.headers["X-Admin"]? != "yes" }
  end

  def secret
    EMPTY_SEGMENT_HITS << "secret #{request.method} #{request.path}"
    "secret"
  end

  def files
    EMPTY_SEGMENT_HITS << "files #{params["path"]?}"
    "files"
  end
end

private def empty_segment_router : Amber::Router::Router
  router = Amber::Router::Router.new
  router.draw :web do
    get "/admin", HelloController, :index
    post "/admin/users", HelloController, :create
    get "/files/*path", HelloController, :show
    get "/users/:id", HelloController, :edit
    get "/:section/admin", HelloController, :destroy
  end
  router
end

# Draws the routes on the live router and starts a server for them. Call it
# from `before_all`: a spec that calls `Amber::Server.reset_instance` replaces
# the router, so routes drawn while the file loads are gone by the time the
# examples run, wherever the suite order puts that spec first.
private def start_empty_segment_server : Int32
  Amber::Server.router.draw :empty_segments do
    get "/segments/admin", EmptySegmentAdminController, :secret
    post "/segments/admin/users", EmptySegmentAdminController, :secret
    get "/segments/files/*path", EmptySegmentAdminController, :files
  end
  pipeline = Amber::Pipe::Pipeline.new
  pipeline.build(:empty_segments) { }
  pipeline.prepare_pipelines
  settings = Amber::Configuration::ServerConfig.new
  settings.keep_alive_timeout_seconds = 0
  server = Amber::Server::BuildHTTPServer.new(pipeline, settings).perform
  port = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true).port
  spawn { server.listen }
  port
end

# Sends one request and returns its status line.
private def status_line_for(port : Int32, request_line : String, extra_headers : String = "") : String
  socket = TCPSocket.new("127.0.0.1", port)
  socket << request_line << "\r\nHost: x\r\nContent-Length: 0\r\nConnection: close\r\n" << extra_headers << "\r\n"
  socket.flush
  socket.read_timeout = 2.seconds
  line = socket.gets(chomp: true) || ""
  socket.close
  line
end

describe Amber::Router::Router do
  describe "#match" do
    router = empty_segment_router

    context "golden path" do
      it "matches /admin" do
        router.match("GET", "/admin").path.should eq "get/admin"
      end
    end

    context "at the boundary: one trailing slash, /admin/" do
      it "still matches /admin" do
        router.match("GET", "/admin/").path.should eq "get/admin"
      end
    end

    context "at the boundary: segments made of dots and %2E that are not . or .." do
      it "takes three dots, written as dots or %2E, as an ordinary segment" do
        router.match("GET", "/users/...").params["id"].should eq "..."
        router.match("GET", "/users/%2e%2e%2e").found?.should be_true
        router.match("GET", "/users/.%2e.").found?.should be_true
      end

      it "rejects incomplete escapes and accepts complete non-dot escapes" do
        {"/users/.%2", "/users/%2"}.each do |path|
          router.match("GET", path).found?.should be_false
        end
        {"/users/%2f", "/users/%3e", "/users/a.b"}.each do |path|
          router.match("GET", path).found?.should be_true
        end
      end

      it "matches /:section/admin with an ordinary section" do
        router.match("GET", "/team/admin").params["section"].should eq "team"
      end
    end

    context "at the boundary: a dot segment followed by a response extension" do
      it "takes /users/a..json as id a., in the json format" do
        router.match("GET", "/users/a..json").params["id"].should eq "a."
      end
    end

    context "just past the boundary: an empty segment" do
      it "does not match //admin" do
        router.match("GET", "//admin").found?.should be_false
      end

      it "does not match /admin// (two trailing slashes)" do
        router.match("GET", "/admin//").found?.should be_false
      end

      it "does not match //admin//users" do
        router.match("POST", "//admin//users").found?.should be_false
      end

      it "does not fold a//b into a glob capture" do
        router.match("GET", "/files/a//b").found?.should be_false
      end
    end

    context "just past the boundary: a dot segment" do
      it "does not match /./admin, even where /:section/admin would take `.`" do
        router.match("GET", "/./admin").found?.should be_false
        router.match("GET", "/../admin").found?.should be_false
      end

      it "does not match /users/.. or /users/." do
        router.match("GET", "/users/..").found?.should be_false
        router.match("GET", "/users/.").found?.should be_false
      end

      it "does not match percent-encoded dots in either case" do
        {"/%2e/admin", "/%2E/admin", "/users/%2E", "/users/%2E%2e", "/users/.%2e"}.each do |path|
          router.match("GET", path).found?.should be_false
        end
      end
    end

    context "just past the boundary: a dot segment left once a response extension is cut off" do
      it "matches the path as sent, extension included, never the dot segment" do
        router.match("GET", "/users/..json").params["id"].should eq "..json"
        router.match("GET", "/users/%2e.json").params["id"].should eq "..json"
        router.match("GET", "/users/...json").params["id"].should eq "...json"
        router.match("GET", "/files/a/...json").params["path"].should eq "a/...json"
      end

      it "does not match /admin/.json as /admin" do
        router.match("GET", "/admin/.json").found?.should be_false
      end
    end
  end

  describe "over a real connection, an action behind a filter" do
    port = 0
    before_all { port = start_empty_segment_server }

    it "runs the filter for the canonical path" do
      EMPTY_SEGMENT_HITS.clear
      status_line_for(port, "GET /segments/admin HTTP/1.1").should eq "HTTP/1.1 403 Forbidden"
      status_line_for(port, "GET /segments/admin HTTP/1.1", "X-Admin: yes\r\n").should eq "HTTP/1.1 200 OK"
      EMPTY_SEGMENT_HITS.should eq ["secret GET /segments/admin"]
    end

    it "answers 404 for //, a trailing // and dot segments, and never runs the action" do
      EMPTY_SEGMENT_HITS.clear
      ["//segments/admin", "/segments//admin", "/segments/admin//", "/./segments/admin",
       "/segments/./admin", "/segments/x/../admin", "/segments/%2e/admin"].each do |path|
        status_line_for(port, "GET #{path} HTTP/1.1", "X-Admin: yes\r\n").should eq "HTTP/1.1 404 Not Found"
      end
      status_line_for(port, "POST //segments//admin//users HTTP/1.1", "X-Admin: yes\r\n").should eq "HTTP/1.1 404 Not Found"
      status_line_for(port, "GET /segments/files/a//b HTTP/1.1").should eq "HTTP/1.1 404 Not Found"
      EMPTY_SEGMENT_HITS.should be_empty
    end

    it "still serves a glob path without empty segments" do
      EMPTY_SEGMENT_HITS.clear
      status_line_for(port, "GET /segments/files/a/b HTTP/1.1").should eq "HTTP/1.1 200 OK"
      EMPTY_SEGMENT_HITS.should eq ["files a/b"]
    end
  end
end
