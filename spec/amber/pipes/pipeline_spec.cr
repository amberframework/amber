require "../../spec_helper"

module Amber
  module Pipe
    # Accepts the first request it is asked about and rejects every later
    # call, so a second check of the same request would answer 404.
    class AcceptsOnceConstraint
      include Amber::Router::Constraint

      getter calls = 0

      def matches?(request : HTTP::Request) : Bool
        @calls += 1
        @calls == 1
      end
    end

    # Records each candidate while the router exposes it to the constraint.
    # Only the first candidate can pass, so rechecking OPTIONS changes Allow.
    class TraceOptionsCandidates
      include Amber::Router::Constraint

      # Returns the verbs in the order the pipeline evaluated their routes.
      getter list_of_verbs = [] of String

      # Accepts exactly the first registration checked for this request.
      def matches?(request : HTTP::Request) : Bool
        route = request.matched_route.payload?
        return false unless route
        @list_of_verbs << route.verb
        @list_of_verbs.size == 1
      end
    end

    # Rejects every request.
    class RejectsAllConstraint
      include Amber::Router::Constraint

      def matches?(request : HTTP::Request) : Bool
        false
      end
    end

    # Rejects every request and counts how often it is asked.
    class CountingRejectsConstraint
      include Amber::Router::Constraint

      getter calls = 0

      def matches?(request : HTTP::Request) : Bool
        @calls += 1
        false
      end
    end

    describe Pipeline do
      it "connects pipes to the pipeline for given valve" do
        pipeline = Pipeline.new

        pipeline.build :api do
          plug Pipe::Logger.new
          plug Pipe::Error.new
        end
        # Should eq 3 because of default pipe
        pipeline.pipeline[:api].size.should eq 2
      end

      describe "with given server config" do
        pipeline = Pipeline.new
        before_each do
          pipeline = Pipeline.new

          Amber::Server.router.draw :web do
            get "/valid/route", HelloController, :world
            get "/index/:name", HelloController, :world
            resources "/hello", HelloController
          end

          pipeline.build :web { }
          pipeline.prepare_pipelines
        end

        describe "#call" do
          it "advertises the selected OPTIONS registration without asking its constraint again" do
            trace = TraceOptionsCandidates.new
            Amber::Server.router.draw :web do
              constraint trace do
                get "/options-once", HelloController, :world
              end
            end
            request = HTTP::Request.new("OPTIONS", "/options-once")
            trace.list_of_verbs.should be_empty
            response = create_request_and_return_io(pipeline, request)
            trace.list_of_verbs.should eq ["OPTIONS", "GET", "HEAD"]
            request.request_constraint_accepted?(request.matched_route).should be_true
            response.status_code.should eq 204
            response.headers["Allow"]?.should eq "OPTIONS"
            response.body.should eq ""
          end

          it "advertises the verbs for a generated OPTIONS route (RFC 9110 section 9.3.7)" do
            response = create_request_and_return_io(pipeline, HTTP::Request.new("OPTIONS", "/valid/route"))
            response.status_code.should eq 204
            response.headers["Allow"].should eq "GET, HEAD, OPTIONS"
            response.body.should eq ""
          end

          context "at the boundary: a method recognized on a different path" do
            it "returns 405 and the exact allowed methods for a known path" do
              response = create_request_and_return_io(pipeline, HTTP::Request.new("POST", "/valid/route"))
              response.status_code.should eq 405
              response.headers["Allow"].should eq "GET, HEAD, OPTIONS"
              response.body.should eq "405 Method Not Allowed\n"
            end
          end

          context "just past the boundary: no route on the requested path" do
            it "returns 404 without an Allow header" do
              response = create_request_and_return_io(pipeline, HTTP::Request.new("POST", "/no-such-route"))
              response.status_code.should eq 404
              response.headers["Allow"]?.should be_nil
            end
          end

          it "answers an unimplemented token before CSRF and keeps the configured security headers" do
            Amber::Server.router.draw :web do
              get "/", HelloController, :world
            end
            guarded = Pipeline.new
            guarded.build :web do
              plug SecurityHeaders.new
              plug CSRF.new
            end
            guarded.prepare_pipelines

            disallowed = create_request_and_return_io(guarded, HTTP::Request.new("DELETE", "/"))
            disallowed.status_code.should eq 405
            disallowed.headers["Allow"].should eq "GET, HEAD, OPTIONS"
            response = create_request_and_return_io(guarded, HTTP::Request.new("M-SEARCH", "/"))
            response.status_code.should eq 501
            response.body.should eq "501 Not Implemented\n"
            response.headers["Allow"]?.should be_nil
            response.headers["X-Content-Type-Options"]?.should eq "nosniff"
            response.headers["X-Frame-Options"]?.should_not be_nil
          end

          it "distinguishes patch from PATCH on the same resource" do
            known = create_request_and_return_io(pipeline, HTTP::Request.new("PATCH", "/hello/1"))
            known.status_code.should eq 200
            known.body.should eq "Update"
            unknown = create_request_and_return_io(pipeline, HTTP::Request.new("patch", "/hello/1"))
            unknown.status_code.should eq 501
            unknown.body.should eq "501 Not Implemented\n"
            unknown.headers["Allow"]?.should be_nil
          end

          it "distinguishes an unknown method from a missing resource" do
            missing = create_request_and_return_io(pipeline, HTTP::Request.new("GET", "/missing"))
            missing.status_code.should eq 404
            missing.headers["Allow"]?.should be_nil
            unknown = create_request_and_return_io(pipeline, HTTP::Request.new("M-SEARCH", "/missing"))
            unknown.status_code.should eq 501
            unknown.headers["Allow"]?.should be_nil
            # Measured 2,892–4,523 bytes per call on M4 Minis with a 1 KiB output buffer.
            # Add 25% to the highest reading and round up to the next KiB (decision 0004).
            expect_allocation_under(6_144_u64, "unimplemented method") do
              # Keep the transport buffer fixed so the budget measures the handler.
              context = create_context(HTTP::Request.new("M-SEARCH", "/missing"))
              output = context.response.output
              output.buffer_size = 1_024 if output.is_a?(IO::Buffered)
              pipeline.call(context)
            end
          end

          it "distinguishes an unknown uppercase method from an invalid name and a missing resource" do
            unknown = create_request_and_return_io(pipeline, HTTP::Request.new("UNREGISTERED", "/valid/route"))
            unknown.status_code.should eq 501
            unknown.body.should eq "501 Not Implemented\n"
            unknown.headers["Allow"]?.should be_nil
            invalid = create_request_and_return_io(pipeline, HTTP::Request.new("POST", "/valid/route", HTTP::Headers{"X-HTTP-Method-Override" => "@"}))
            invalid.status_code.should eq 404
            invalid.headers["Allow"]?.should be_nil
            missing = create_request_and_return_io(pipeline, HTTP::Request.new("OPTIONS", "/no-such-route"))
            missing.status_code.should eq 404
            missing.headers["Allow"]?.should be_nil
          end

          it "advertises HTTP methods on a shared socket path and preserves a socket-only 404" do
            Amber::Server.router.draw :web do
              get "/shared-channel", HelloController, :world
              websocket "/shared-channel", UserSocket
              websocket "/only-channel", UserSocket
            end
            shared = create_request_and_return_io(pipeline, HTTP::Request.new("POST", "/shared-channel"))
            shared.status_code.should eq 405
            shared.headers["Allow"].should eq "GET, HEAD, OPTIONS"
            socket = create_request_and_return_io(pipeline, HTTP::Request.new("POST", "/only-channel"))
            socket.status_code.should eq 404
            socket.headers["Allow"]?.should be_nil
          end

          it "counts an accepted literal extension exactly once while computing Allow" do
            once = AcceptsOnceConstraint.new
            route = Amber::Route.new("get", "/chosen.md", ->(_context : HTTP::Server::Context) { })
            route.request_constraint = once
            Amber::Server.router.add(route)
            once.calls.should eq 0
            response = create_request_and_return_io(pipeline, HTTP::Request.new("POST", "/chosen.md"))
            response.status_code.should eq 405
            response.headers["Allow"].should eq "GET"
            once.calls.should eq 1
          end

          it "sets Vary after either outcome of a literal extension constraint" do
            Amber::Server.router.draw :web do
              constraint Amber::Router::Constraints::Accept.new("application/json") do
                get "/literal.json", HelloController, :world
              end
            end
            ["text/plain", "", "application/json"].each do |value|
              headers = HTTP::Headers.new
              headers["Accept"] = value unless value.empty?
              request = HTTP::Request.new("GET", "/literal.json", headers)
              request.negotiated_by_accept?.should be_false
              response = create_request_and_return_io(pipeline, request)
              request.negotiated_by_accept?.should be_true
              response.status_code.should eq(value == "application/json" ? 200 : 404)
              response.headers["Vary"]?.should eq "Accept"
            end
          end

          it "varies a generated OPTIONS response when only a sibling consults Accept (RFC 9110 sections 9.3.7 and 12.5.5)" do
            Amber::Server.router.draw :web do
              get "/mixed-options", HelloController, :world
              constraint Amber::Router::Constraints::Accept.new("application/json") do
                post "/mixed-options", HelloController, :world
              end
            end

            # Keep the companion fixed while POST drops out of Allow and returns.
            ["application/json;q=0.001", "application/json;q=0", "text/plain", "", "application/json;q=0.001"].each do |value|
              headers = HTTP::Headers.new
              headers["Accept"] = value unless value.empty?
              request = HTTP::Request.new("OPTIONS", "/mixed-options", headers)
              request.negotiated_by_accept?.should be_false
              response = create_request_and_return_io(pipeline, request)
              request.negotiated_by_accept?.should be_true
              response.status_code.should eq 204
              response.body.should eq ""
              response.headers["Allow"].should eq(value == "application/json;q=0.001" ? "GET, HEAD, POST, OPTIONS" : "GET, HEAD, OPTIONS")
              response.headers["Vary"]?.should eq "Accept"
            end

            plain = create_request_and_return_io(pipeline, HTTP::Request.new("OPTIONS", "/valid/route"))
            plain.headers["Vary"]?.should be_nil
            expect_allocation_under(8_192_u64, "OPTIONS with an Accept-constrained sibling") do
              create_request_and_return_io(pipeline, HTTP::Request.new("OPTIONS", "/mixed-options", HTTP::Headers{"Accept" => "application/json"}))
            end
          end

          it "varies an early method response whenever a candidate consults Accept" do
            Amber::Server.router.draw :web do
              constraint Amber::Router::Constraints::Accept.new("application/json") do
                get "/method-choice", HelloController, :world
              end
            end
            {"application/json" => 405, "text/plain" => 404}.each do |value, status|
              request = HTTP::Request.new("POST", "/method-choice", HTTP::Headers{"Accept" => value})
              request.negotiated_by_accept?.should be_false
              response = create_request_and_return_io(pipeline, request)
              request.negotiated_by_accept?.should be_true
              response.status_code.should eq status
              response.headers["Vary"]?.should eq "Accept"
            end
          end

          it "distinguishes a registered method on another path from an absent resource" do
            Amber::Server.router.add(Amber::Route.new("z", "/extension", ->(_context : HTTP::Server::Context) { }))
            disallowed = create_request_and_return_io(pipeline, HTTP::Request.new("Z", "/valid/route"))
            disallowed.status_code.should eq 405
            disallowed.headers["Allow"].should eq "GET, HEAD, OPTIONS"
            disallowed.body.should eq "405 Method Not Allowed\n"
            missing = create_request_and_return_io(pipeline, HTTP::Request.new("Z", "/absent"))
            missing.status_code.should eq 404
            missing.headers["Allow"]?.should be_nil
          end

          it "varies both a nested Accept route and its fallback, then clears the dependency on a new request" do
            Amber::Server.router.draw :web do
              constraint Amber::Router::Constraints::Accept.new("application/json") do
                constraint Amber::Router::Constraints::Accept.new("application/json") do
                  get "/variant", HelloController, :world
                end
              end
              get "/variant", HelloController, :index
            end
            ["application/json", "text/plain", ""].each do |value|
              headers = HTTP::Headers.new
              headers["Accept"] = value unless value.empty?
              request = HTTP::Request.new("GET", "/variant", headers)
              request.negotiated_by_accept?.should be_false
              response = create_request_and_return_io(pipeline, request)
              request.negotiated_by_accept?.should be_true
              response.status_code.should eq 200
              response.body.should eq(value == "application/json" ? "Hello World!" : "Index")
              response.headers["Vary"]?.should eq "Accept"
            end
            plain = create_request_and_return_io(pipeline, HTTP::Request.new("GET", "/valid/route"))
            plain.headers["Vary"]?.should be_nil
          end

          it "varies responses selected by an Accept constraint (RFC 9110 section 12.5.5)" do
            Amber::Server.router.draw :web do
              constraint Amber::Router::Constraints::Accept.new("application/json") do
                get "/negotiated", HelloController, :world
              end
            end
            headers = HTTP::Headers{"Accept" => "application/json"}
            response = create_request_and_return_io(pipeline, HTTP::Request.new("GET", "/negotiated", headers))
            response.status_code.should eq 200
            response.headers["Vary"]?.should eq "Accept"
          end
        end

        it "asks a declared extension route's request constraint once" do
          accepts_once = AcceptsOnceConstraint.new
          Amber::Server.router.draw :web do
            get "/report", HelloController, :world
            constraint accepts_once do
              get "/report.md", HelloController, :world
            end
          end

          request = HTTP::Request.new("GET", "/report.md")
          create_request_and_return_io(pipeline, request).status_code.should eq 200
          accepts_once.calls.should eq 1
        end

        it "checks the finally matched route's constraint after a preflight lookup accepted another route" do
          accepts_once = AcceptsOnceConstraint.new
          rejects_all = RejectsAllConstraint.new
          Amber::Server.router.draw :web do
            constraint rejects_all do
              get "/summary", HelloController, :world
            end
            constraint accepts_once do
              get "/summary.md", HelloController, :world
            end
          end

          request = HTTP::Request.new("GET", "/summary.md")
          Amber::Server.router.route_defined?(request).should be_true
          create_request_and_return_io(pipeline, request).status_code.should eq 404
        end

        it "asks the first route's constraint once when no later route on its path accepts the request" do
          first_version = CountingRejectsConstraint.new
          second_version = CountingRejectsConstraint.new
          Amber::Server.router.draw :web do
            constraint first_version do
              get "/counted-versions", HelloController, :world
            end
            constraint second_version do
              get "/counted-versions", HelloController, :world
            end
          end

          create_request_and_return_io(pipeline, HTTP::Request.new("GET", "/counted-versions")).status_code.should eq 404
          first_version.calls.should eq 1
          second_version.calls.should eq 1
        end

        it "asks a lone route's constraint once when it rejects the request" do
          lone_version = CountingRejectsConstraint.new
          Amber::Server.router.draw :web do
            constraint lone_version do
              get "/counted-lone", HelloController, :world
            end
          end

          create_request_and_return_io(pipeline, HTTP::Request.new("GET", "/counted-lone")).status_code.should eq 404
          lone_version.calls.should eq 1
        end

        it "asks each route's constraint once on a path that ends in a response extension when none accepts" do
          first_version = CountingRejectsConstraint.new
          second_version = CountingRejectsConstraint.new
          Amber::Server.router.draw :web do
            constraint first_version do
              get "/counted-export.json", HelloController, :world
            end
            constraint second_version do
              get "/counted-export.json", HelloController, :world
            end
          end

          create_request_and_return_io(pipeline, HTTP::Request.new("GET", "/counted-export.json")).status_code.should eq 404
          first_version.calls.should eq 1
          second_version.calls.should eq 1
        end

        it "raises exception when route not found" do
          request = HTTP::Request.new("GET", "/bad/route")
          create_request_and_return_io(pipeline, request).status_code.should eq 404
        end

        it "routes" do
          request = HTTP::Request.new("GET", "/index/elias")
          response = create_request_and_return_io(pipeline, request)
          response.body.should eq "Hello World!"
          response.headers[HTTP::Server::Context::CONTENT_TYPE].should eq "text/html"
        end

        it "responds to GET request" do
          request = HTTP::Request.new("GET", "/hello")
          response = create_request_and_return_io(pipeline, request)
          response.body.should eq "Index"
          response.headers[HTTP::Server::Context::CONTENT_TYPE].should eq "text/html"
        end

        it "responds to PUT request" do
          request = HTTP::Request.new("PUT", "/hello/1")
          response = create_request_and_return_io(pipeline, request)
          response.body.should eq "Update"
          response.headers[HTTP::Server::Context::CONTENT_TYPE].should eq "text/html"
        end

        it "responds to PATCH request" do
          request = HTTP::Request.new("PATCH", "/hello/1")
          response = create_request_and_return_io(pipeline, request)
          response.body.should eq "Update"
          response.headers[HTTP::Server::Context::CONTENT_TYPE].should eq "text/html"
        end

        it "responds to POST request" do
          request = HTTP::Request.new("POST", "/hello")
          response = create_request_and_return_io(pipeline, request)
          response.body.should eq "Create"
          response.headers[HTTP::Server::Context::CONTENT_TYPE].should eq "text/html"
        end

        it "responds to DELETE request" do
          request = HTTP::Request.new("DELETE", "/hello/1")
          response = create_request_and_return_io(pipeline, request)
          response.body.should eq "Destroy"
          response.headers[HTTP::Server::Context::CONTENT_TYPE].should eq "text/html"
        end

        it "responds to HEAD request" do
          request = HTTP::Request.new("HEAD", "/hello/1")
          response = create_request_and_return_io(pipeline, request)
          response.headers["Content-Length"].should eq "0"
          response.body.empty?.should be_true
          response.headers[HTTP::Server::Context::CONTENT_TYPE].should eq "text/html"
        end
      end

      it "sends the route's security headers on the 404 for a request no route on the path accepts" do
        Amber::Server.router.draw :web do
          constraint RejectsAllConstraint.new do
            get "/guarded-versions", HelloController, :world
          end
          constraint RejectsAllConstraint.new do
            get "/guarded-versions", HelloController, :world
          end
        end
        guarded_pipeline = Pipeline.new
        guarded_pipeline.build :web do
          plug Amber::Pipe::SecurityHeaders.new
        end
        guarded_pipeline.prepare_pipelines

        response = create_request_and_return_io(guarded_pipeline, HTTP::Request.new("GET", "/guarded-versions"))
        response.status_code.should eq 404
        response.headers["X-Content-Type-Options"]?.should eq "nosniff"
        response.headers["X-Frame-Options"]?.should_not be_nil
      end
    end
  end
end
