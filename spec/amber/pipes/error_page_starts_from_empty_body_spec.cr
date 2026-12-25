require "../../spec_helper"
require "../../support/http2_test_client"

# An action that writes part of a body and then raises. The error page that
# answers it is the whole body: the client never receives the abandoned
# bytes, whichever output held them.

private ABANDONED = %({"partial":"secret_data")

private def failing_after_partial_write(exception : Exception, written : String | Bytes = ABANDONED)
  ->(context : HTTP::Server::Context) do
    context.response.write(written.to_slice)
    raise exception
  end
end

private def draw_route_for_root : Nil
  Amber::Server.router.draw :web do
    get "/", HelloController, :index
  end
end

# Whether a shared cache (a proxy or a CDN) may store a response with these
# headers and serve it to another client, per RFC 9111 section 3: it carries
# explicit freshness and nothing that keeps it out of a shared cache.
private def storable_by_a_shared_cache?(headers : HTTP::Headers) : Bool
  list_of_directives = headers.get?("Cache-Control").try(&.join(",").downcase.split(',').map(&.strip)) || [] of String
  return false if list_of_directives.any? { |directive| directive == "no-store" || directive.starts_with?("private") }

  headers.has_key?("Expires") || list_of_directives.any? { |directive| directive.starts_with?("max-age") || directive.starts_with?("s-maxage") || directive == "public" }
end

# Serves *handler* on a loopback port from a slot pool, so an HTTP/1.1
# request gets an `Amber::Server::SlotResponse` and an HTTP/2 request an
# `Amber::HTTP2::StreamResponse`, the responses a running application uses.
private def serving_from_a_slot_pool(handler : HTTP::Handler, &)
  pool = Amber::Server::RequestSlotPool.new(8, Amber::Server::RequestSlotPool::DEFAULT_BUFFER_BYTESIZE)
  server = Amber::HTTP2::DualProtocolServer.new(handler, Amber::Configuration::HTTP2Config.new, pool, pool.buffer_bytesize)
  address = server.bind_tcp("127.0.0.1", 0)
  spawn(name: "error page spec server") { server.listen }
  begin
    yield address.port
  ensure
    server.close unless server.closed?
  end
end

# Records the class of the response it is given, then calls the next handler.
private class RecordsResponseClass
  include HTTP::Handler

  getter list_of_response_class_names = [] of String

  def call(context : HTTP::Server::Context)
    @list_of_response_class_names << context.response.class.name
    call_next(context)
  end
end

# A pipe that says how to cache its response, writes part of a body and then
# rejects the request.
private class WritesThenRaisesBadRequest
  include HTTP::Handler

  def call(context : HTTP::Server::Context)
    context.response.headers["Cache-Control"] = "public, max-age=600"
    context.response.headers["ETag"] = %("abandoned")
    context.response.print(ABANDONED)
    raise Amber::Exceptions::BadRequest.new("Malformed body")
  end
end

# An action that sets one cookie and deletes another through `cookies`, then
# raises.
private class SetsCookiesThenRaises
  include HTTP::Handler

  def call(context : HTTP::Server::Context)
    context.cookies["basket"] = "of-the-failed-request"
    context.cookies.delete("remembered")
    context.session["user_id"] = "7"
    raise "Oops!"
  end
end

private def answer(handler : HTTP::Handler, headers : HTTP::Headers = HTTP::Headers.new) : HTTP::Client::Response
  create_request_and_return_io(handler, HTTP::Request.new("GET", "/", headers))
end

module Amber
  module Pipe
    describe "an error page after a partly written body" do
      it "is the whole body when Compression held the partial bytes back (403)" do
        draw_route_for_root
        compression = Compression.new
        error = Error.new
        compression.next = error
        error.next = failing_after_partial_write(Amber::Exceptions::Forbidden.new("Denied"))

        response = answer(compression, HTTP::Headers{"Accept-Encoding" => "gzip"})

        response.status_code.should eq 403
        response.body.should eq "Denied"
        response.headers["Content-Encoding"]?.should be_nil
      end

      it "is the whole body when Compression held the partial bytes back (500)" do
        draw_route_for_root
        compression = Compression.new
        error = Error.new
        compression.next = error
        error.next = failing_after_partial_write(Exception.new("Oops!"))

        response = answer(compression, HTTP::Headers{"Accept-Encoding" => "gzip"})

        response.status_code.should eq 500
        response.body.should match(/\AThe server could not answer this request\.\nRequest ID: [0-9a-f]{32}\z/)
      end

      it "is the whole body when Compression had already chosen a coding" do
        draw_route_for_root
        compression = Compression.new
        error = Error.new
        compression.next = error
        # More than the 1,024 bytes Compression holds back and less than the
        # response's own buffer, so compressed bytes are buffered and unsent.
        error.next = failing_after_partial_write(Exception.new("Oops!"), "secret_data " * 200)

        response = answer(compression, HTTP::Headers{"Accept-Encoding" => "gzip"})

        response.status_code.should eq 500
        response.headers["Content-Encoding"]?.should be_nil
        response.body.should match(/\AThe server could not answer this request\.\nRequest ID: [0-9a-f]{32}\z/)
      end

      it "is the whole body with no Compression pipe, where the response's own buffer held the bytes" do
        draw_route_for_root
        error = Error.new
        error.next = failing_after_partial_write(Amber::Exceptions::Forbidden.new("Denied"))

        response = answer(error)

        response.status_code.should eq 403
        response.body.should eq "Denied"
      end

      it "is the whole body when the Error pipe runs before Compression" do
        draw_route_for_root
        error = Error.new
        compression = Compression.new
        error.next = compression
        compression.next = failing_after_partial_write(Exception.new("Oops!"))

        response = answer(error, HTTP::Headers{"Accept-Encoding" => "gzip"})

        response.status_code.should eq 500
        response.body.should match(/\AThe server could not answer this request\.\nRequest ID: [0-9a-f]{32}\z/)
      end

      it "drops the headers that described the abandoned body and keeps the rest" do
        draw_route_for_root
        error = Error.new
        error.next = ->(context : HTTP::Server::Context) do
          context.response.headers["X-Frame-Options"] = "DENY"
          context.response.headers["Access-Control-Allow-Origin"] = "https://app.example"
          context.response.headers["Vary"] = "Origin"
          context.response.headers["Content-Encoding"] = "gzip"
          context.response.headers["Content-Length"] = "4096"
          context.response.headers["ETag"] = %("abandoned")
          context.response.headers["Last-Modified"] = "Mon, 07 Dec 2026 10:00:00 GMT"
          context.response.headers["Content-Digest"] = "sha-256=:abandoned:"
          context.response.headers["repr-digest"] = "sha-256=:abandoned:"
          context.response.headers["Content-Location"] = "/reports/7.json"
          context.response.headers["Content-Language"] = "de"
          context.response.print(ABANDONED)
          raise Amber::Exceptions::Forbidden.new("Denied")
        end

        response = answer(error)

        response.status_code.should eq 403
        response.body.should eq "Denied"
        response.headers["X-Frame-Options"].should eq "DENY"
        response.headers["Access-Control-Allow-Origin"].should eq "https://app.example"
        response.headers["Vary"].should eq "Origin, Accept"
        response.headers["Content-Length"].should eq "Denied".bytesize.to_s
        {"Content-Encoding", "ETag", "Last-Modified", "Content-Digest", "Repr-Digest", "Content-Location", "Content-Language"}.each do |name|
          response.headers[name]?.should be_nil
        end
      end

      it "is kept out of every cache, whatever the failed action said about caching its own response" do
        draw_route_for_root
        error = Error.new
        error.next = ->(context : HTTP::Server::Context) do
          context.response.headers["Cache-Control"] = "public, max-age=600"
          context.response.headers["Expires"] = "Tue, 08 Dec 2026 10:00:00 GMT"
          context.response.headers["Surrogate-Control"] = "max-age=600"
          context.response.headers["CDN-Cache-Control"] = "max-age=600"
          context.response.print(ABANDONED)
          raise "Oops!"
        end

        response = answer(error)

        response.status_code.should eq 500
        response.headers["Cache-Control"].should eq "no-store"
        {"Expires", "Surrogate-Control", "CDN-Cache-Control", "Pragma", "Age"}.each do |name|
          response.headers[name]?.should be_nil
        end
        storable_by_a_shared_cache?(response.headers).should be_false
      end

      it "is kept out of every cache when the failed action wrote nothing" do
        draw_route_for_root
        error = Error.new
        error.next = ->(context : HTTP::Server::Context) do
          context.response.headers["Cache-Control"] = "public, s-maxage=600"
          raise Amber::Exceptions::Forbidden.new("Denied")
        end

        response = answer(error)

        response.status_code.should eq 403
        storable_by_a_shared_cache?(response.headers).should be_false
      end

      it "sets none of the cookies the failed action set" do
        draw_route_for_root
        error = Error.new
        error.next = ->(context : HTTP::Server::Context) do
          context.response.cookies << HTTP::Cookie.new("basket", "of-the-failed-request")
          context.response.headers.add("Set-Cookie", "tracking=written-as-a-header")
          context.response.print(ABANDONED)
          raise "Oops!"
        end

        response = answer(error)

        response.status_code.should eq 500
        response.headers["Set-Cookie"]?.should be_nil
        response.cookies.size.should eq 0
      end

      it "sets none of the cookies the failed action set or deleted through `cookies`, through the whole pipeline" do
        Amber::Server.router.draw :web do
          get "/", HelloController, :index
        end
        pipeline = Pipeline.new
        pipeline.build :web do
          plug Error.new
          plug Amber::Pipe::Session.new
          plug SetsCookiesThenRaises.new
        end
        pipeline.prepare_pipelines

        response = answer(pipeline, HTTP::Headers{"Cookie" => "remembered=yes"})

        response.status_code.should eq 500
        response.headers["Set-Cookie"]?.should be_nil
        response.cookies.size.should eq 0
      end

      it "answers a bad request from the pipeline with the whole page and no-store" do
        Amber::Server.router.draw :web do
          get "/", HelloController, :index
        end
        pipeline = Pipeline.new
        pipeline.build :web do
          plug WritesThenRaisesBadRequest.new
        end
        pipeline.prepare_pipelines

        response = answer(pipeline)

        response.status_code.should eq 400
        response.body.should_not contain("secret_data")
        response.body.should contain("Malformed body")
        response.headers["ETag"]?.should be_nil
        storable_by_a_shared_cache?(response.headers).should be_false
      end

      it "is the whole body on the responses a running server uses, over HTTP/1.1 and HTTP/2" do
        draw_route_for_root
        recorder = RecordsResponseClass.new
        compression = Compression.new
        error = Error.new
        recorder.next = compression
        compression.next = error
        error.next = ->(context : HTTP::Server::Context) do
          context.response.headers["Cache-Control"] = "public, max-age=600"
          context.response.print("secret_data " * 200)
          raise "Oops!"
        end

        serving_from_a_slot_pool(recorder) do |port|
          over_http1 = HTTP::Client.get("http://127.0.0.1:#{port}/", headers: HTTP::Headers{"Accept-Encoding" => "identity"})
          over_http1.status_code.should eq 500
          over_http1.body.should match(/\AThe server could not answer this request\.\nRequest ID: [0-9a-f]{32}\z/)
          over_http1.headers["Cache-Control"].should eq "no-store"

          socket = TCPSocket.new("127.0.0.1", port)
          socket.tcp_nodelay = true
          client = HTTP2TestClient.new(socket, 65_535)
          over_http2 = client.response(client.send_request("GET", "/", [{"accept-encoding", "gzip"}]))
          over_http2.status.should eq 500
          over_http2.body_text.should match(/\AThe server could not answer this request\.\nRequest ID: [0-9a-f]{32}\z/)
          over_http2.header("cache-control").should eq "no-store"
          over_http2.header("content-encoding").should be_nil
          client.close
        end

        # Request slots, and their `SlotResponse`, need Crystal 1.22; an
        # older Crystal serves HTTP/1.1 with the standard library's response.
        {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
          recorder.list_of_response_class_names.should eq ["Amber::Server::SlotResponse", "Amber::HTTP2::StreamResponse"]
        {% else %}
          recorder.list_of_response_class_names.should eq ["HTTP::Server::Response", "Amber::HTTP2::StreamResponse"]
        {% end %}
      end

      it "raises again, with no page, once the partial body has gone to the client" do
        draw_route_for_root
        error = Error.new
        error.next = ->(context : HTTP::Server::Context) do
          context.response.print(ABANDONED)
          context.response.flush
          raise "Oops!"
        end
        io = IO::Memory.new
        context = HTTP::Server::Context.new(HTTP::Request.new("GET", "/"), HTTP::Server::Response.new(io))

        expect_raises(Exception, "Oops!") { error.call(context) }
        io.to_s.should contain(ABANDONED)
        io.to_s.should_not contain("Oops!")
      end

      it "closes a compressor the abandoned body had chosen, and none of its stream reaches the client" do
        io = IO::Memory.new
        context = HTTP::Server::Context.new(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept-Encoding" => "gzip"}), HTTP::Server::Response.new(io))
        context.response.content_type = "text/plain"
        compressed_output = Compression::CompressedOutput.new(context.response.output, context, 6, nil)
        context.response.output = compressed_output
        context.response.print("secret_data " * 200)
        context.response.headers["Content-Encoding"]?.should eq "gzip"

        Amber::Pipe::UnsentResponseBody.discard(context)

        compressed_output.closed?.should be_true
        context.response.output.should_not be(compressed_output)
        context.response.print("Oops!")
        context.response.close
        io.rewind
        response = HTTP::Client::Response.from_io(io, decompress: false)
        response.headers["Content-Encoding"]?.should be_nil
        response.body.should eq "Oops!"
      end

      it "empties a response for a caller that writes its own answer" do
        io = IO::Memory.new
        context = HTTP::Server::Context.new(HTTP::Request.new("GET", "/"), HTTP::Server::Response.new(io))
        context.response.print(ABANDONED)
        Amber::Pipe::UnsentResponseBody.discard(context)
        context.response.print("Bad request")
        context.response.close

        io.rewind
        HTTP::Client::Response.from_io(io, decompress: false).body.should eq "Bad request"
      end
    end
  end
end
