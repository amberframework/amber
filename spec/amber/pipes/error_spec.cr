require "../../spec_helper"
require "log/spec"

module Amber
  module Pipe
    describe Error do
      it "returns status code 404 when route not found" do
        router = Error.new
        request = HTTP::Request.new("GET", "/")

        response = create_request_and_return_io(router, request)

        response.status_code.should eq 404
      end

      it "returns status code 500 for all other exceptions" do
        error = Error.new
        error.next = ->(_context : HTTP::Server::Context) { raise "Oops!" }
        request = HTTP::Request.new("GET", "/")

        Amber::Server.router.draw :web do
          get "/", HelloController, :index
        end

        response = create_request_and_return_io(error, request)

        response.status_code.should eq 500
      end

      it "raises a client error again, with no error page and no error logged" do
        error = Error.new
        error.next = ->(_context : HTTP::Server::Context) { raise HTTP::Server::ClientError.new("Request body cut short") }
        request = HTTP::Request.new("GET", "/")

        Amber::Server.router.draw :web do
          get "/", HelloController, :index
        end

        ::Log.capture("*", :error) do |logs|
          expect_raises(HTTP::Server::ClientError, "Request body cut short") do
            create_request_and_return_io(error, request)
          end
          logs.empty
        end
      end
    end
  end
end
