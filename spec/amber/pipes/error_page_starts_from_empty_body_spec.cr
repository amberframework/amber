require "../../spec_helper"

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
        response.body.should eq "Oops!"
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
        response.body.should eq "Oops!"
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
        response.body.should eq "Oops!"
      end

      it "drops the headers that described the abandoned body and keeps the rest" do
        draw_route_for_root
        error = Error.new
        error.next = ->(context : HTTP::Server::Context) do
          context.response.headers["X-Frame-Options"] = "DENY"
          context.response.headers["Access-Control-Allow-Origin"] = "https://app.example"
          context.response.headers["Content-Encoding"] = "gzip"
          context.response.headers["Content-Length"] = "4096"
          context.response.headers["ETag"] = %("abandoned")
          context.response.cookies << HTTP::Cookie.new("kept", "yes")
          context.response.print(ABANDONED)
          raise Amber::Exceptions::Forbidden.new("Denied")
        end

        response = answer(error)

        response.status_code.should eq 403
        response.body.should eq "Denied"
        response.headers["X-Frame-Options"].should eq "DENY"
        response.headers["Access-Control-Allow-Origin"].should eq "https://app.example"
        response.headers["Content-Encoding"]?.should be_nil
        response.headers["ETag"]?.should be_nil
        response.headers["Content-Length"].should eq "Denied".bytesize.to_s
        response.cookies["kept"].value.should eq "yes"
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

      it "empties a response for a caller that writes its own answer, as the pipeline does for a bad request" do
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
