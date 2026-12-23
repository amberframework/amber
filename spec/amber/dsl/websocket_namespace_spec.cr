require "../../spec_helper"

private struct WebSocketNamespace1556Socket < Amber::WebSockets::ClientSocket
  def on_connect : Bool
    true
  end
end

private class WebSocketNamespace1556Error < Exception
end

private def draw_with_schema_router_1556(router : Amber::Router::Router, valve : Symbol, &)
  with Amber::DSL::SchemaRouter.new(router, valve, router.scope) yield
end

module Amber::DSL
  describe Router do
    describe "#websocket" do
      it "preserves the enclosing namespace prefix when registering a socket route" do
        original_routes = Amber::Server.router.socket_routes.dup
        begin
          router = Amber::Router::Router.new
          router.draw :web do
            namespace "/admin_1556" do
              websocket "/ws", WebSocketNamespace1556Socket
            end
          end

          added_paths = Amber::Server.router.socket_routes[original_routes.size..].map(&.[:path])
          added_paths.should eq(["/admin_1556/ws"])
        ensure
          Amber::Server.router.socket_routes = original_routes
        end
      end

      context "at the boundary: nested namespaces, scoped draw, URL api_version, and slash normalization" do
        it "joins single, nested, trailing-slash, and leading-slash-free socket paths cleanly" do
          original_routes = Amber::Server.router.socket_routes.dup
          begin
            router = Amber::Router::Router.new
            router.draw :web do
              namespace "/api_1556/" do
                namespace "/v1" do
                  websocket "/events", WebSocketNamespace1556Socket
                end
              end

              namespace "/slash_1556/" do
                websocket "updates", WebSocketNamespace1556Socket
                websocket "", WebSocketNamespace1556Socket
              end

              api_version "v2", strategy: :url, prefix: "/api_1556" do
                websocket "/stream", WebSocketNamespace1556Socket
              end
            end

            router.draw :web, "/scoped_1556" do
              websocket "/live", WebSocketNamespace1556Socket
            end

            added_paths = Amber::Server.router.socket_routes[original_routes.size..].map(&.[:path])
            added_paths.should eq(["/api_1556/v1/events", "/slash_1556/updates", "/slash_1556/", "/api_1556/v2/stream", "/scoped_1556/live"])
          ensure
            Amber::Server.router.socket_routes = original_routes
          end
        end
      end

      context "just past the boundary: exiting or raising out of a namespace block" do
        it "drops the namespace prefix for subsequent websocket routes" do
          original_routes = Amber::Server.router.socket_routes.dup
          begin
            router = Amber::Router::Router.new
            expect_raises(WebSocketNamespace1556Error, "abort namespace") do
              router.draw :web do
                namespace "/aborted_1556" do
                  websocket "/inside", WebSocketNamespace1556Socket
                  raise WebSocketNamespace1556Error.new("abort namespace")
                end
              end
            end

            router.draw :web do
              websocket "/outside_1556", WebSocketNamespace1556Socket
            end

            paths = Amber::Server.router.socket_routes.map(&.[:path])
            paths.should contain("/aborted_1556/inside")
            paths.should contain("/outside_1556")
            paths.should_not contain("/aborted_1556/outside_1556")
          ensure
            Amber::Server.router.socket_routes = original_routes
          end
        end
      end
    end
  end

  describe SchemaRouter do
    describe "#websocket" do
      it "preserves the enclosing namespace prefix when registering a socket route" do
        original_routes = Amber::Server.router.socket_routes.dup
        begin
          router = Amber::Router::Router.new
          draw_with_schema_router_1556(router, :api) do
            namespace "/schema_admin_1556" do
              websocket "/ws", WebSocketNamespace1556Socket
            end
          end

          added_paths = Amber::Server.router.socket_routes[original_routes.size..].map(&.[:path])
          added_paths.should eq(["/schema_admin_1556/ws"])
        ensure
          Amber::Server.router.socket_routes = original_routes
        end
      end

      context "at the boundary: nested namespaces and missing leading slash" do
        it "normalizes scoped websocket paths" do
          original_routes = Amber::Server.router.socket_routes.dup
          begin
            router = Amber::Router::Router.new
            draw_with_schema_router_1556(router, :api) do
              namespace "/schema_1556/" do
                namespace "/v1" do
                  websocket "feed", WebSocketNamespace1556Socket
                  websocket "", WebSocketNamespace1556Socket
                end
              end
            end

            added_paths = Amber::Server.router.socket_routes[original_routes.size..].map(&.[:path])
            added_paths.should eq(["/schema_1556/v1/feed", "/schema_1556/v1"])
          ensure
            Amber::Server.router.socket_routes = original_routes
          end
        end
      end

      context "just past the boundary: raising inside a namespace block" do
        it "restores scope so subsequent websocket routes stay unprefixed" do
          original_routes = Amber::Server.router.socket_routes.dup
          begin
            router = Amber::Router::Router.new
            expect_raises(WebSocketNamespace1556Error, "abort schema namespace") do
              draw_with_schema_router_1556(router, :api) do
                namespace "/schema_abort_1556" do
                  websocket "/inside", WebSocketNamespace1556Socket
                  raise WebSocketNamespace1556Error.new("abort schema namespace")
                end
              end
            end

            draw_with_schema_router_1556(router, :api) do
              websocket "/schema_outside_1556", WebSocketNamespace1556Socket
            end

            paths = Amber::Server.router.socket_routes.map(&.[:path])
            paths.should contain("/schema_abort_1556/inside")
            paths.should contain("/schema_outside_1556")
            paths.should_not contain("/schema_abort_1556/schema_outside_1556")
          ensure
            Amber::Server.router.socket_routes = original_routes
          end
        end
      end
    end
  end
end
