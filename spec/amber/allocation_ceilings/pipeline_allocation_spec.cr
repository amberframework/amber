require "../../spec_helper"

# Bytes allocated by one whole request: parsing its bytes, the pipeline,
# routing, the controller action and the response, against a ceiling.
#
# RFC 9110 section 8.6 sets no upper limit on Content-Length; a server
# answers a body larger than it accepts with an error. Amber's limit for a
# URL-encoded form is `max_form_body_bytes`, set here to 4,096 bytes so each
# call stays small; the default (8,388,608) runs the same code. Each ceiling
# is the highest value measured over 50 runs on 2026-12-10, plus 25 to 40
# percent, rounded up
# (docs/decisions/0004-allocation-ceilings-are-measured-plus-a-quarter.md).

private PIPELINE_GET_CEILING          = 45_056_u64 # measured 35,440 to 35,603
private PIPELINE_FORM_LIMIT_CEILING   = 79_872_u64 # measured 62,419 to 63,049
private PIPELINE_FORM_REFUSED_CEILING = 48_128_u64 # measured 37,216 to 37,876
private PIPELINE_FORM_LIMIT           =  4_096_u32

private class AllocationCeilingController < Amber::Controller::Base
  def show : String
    params["id"]
  end

  def create : String
    params["title"]? || ""
  end
end

# Parses *raw* as the server does, sends it through *pipeline* and returns
# the response status. *form_limit*, when given, becomes the request's
# `max_form_body_bytes`.
private def send_through(pipeline : Amber::Pipe::Pipeline, raw : String, form_limit : UInt32? = nil) : Int32
  request = HTTP::Request.from_io(IO::Memory.new(raw))
  fail "expected a request, got #{request.inspect}" unless request.is_a?(HTTP::Request)
  if form_limit
    limits = Amber::Configuration::ParamsConfig.new
    limits.max_form_body_bytes = form_limit
    request.param_budget = Amber::Router::Parsers::ParamBudget.new(limits)
  end
  context = HTTP::Server::Context.new(request, HTTP::Server::Response.new(IO::Memory.new))
  pipeline.call(context)
  context.response.close
  context.response.status_code
end

# Sends *raw* like `send_through` and returns the whole response, for the
# assertions made outside a measurement.
private def response_to(pipeline : Amber::Pipe::Pipeline, raw : String, form_limit : UInt32) : HTTP::Client::Response
  request = HTTP::Request.from_io(IO::Memory.new(raw))
  fail "expected a request, got #{request.inspect}" unless request.is_a?(HTTP::Request)
  limits = Amber::Configuration::ParamsConfig.new
  limits.max_form_body_bytes = form_limit
  request.param_budget = Amber::Router::Parsers::ParamBudget.new(limits)
  output = IO::Memory.new
  context = HTTP::Server::Context.new(request, HTTP::Server::Response.new(output))
  pipeline.call(context)
  context.response.close
  output.rewind
  HTTP::Client::Response.from_io(output, decompress: false)
end

# A URL-encoded POST whose body, `title=` included, is *body_bytesize* bytes.
private def form_post_bytes(body_bytesize : UInt32) : String
  body = body_bytesize.zero? ? "" : "title=#{"t" * (body_bytesize - "title=".bytesize)}"
  "POST /allocation-ceilings HTTP/1.1\r\nHost: example.com\r\n" \
  "Content-Type: application/x-www-form-urlencoded\r\nContent-Length: #{body.bytesize}\r\n\r\n#{body}"
end

describe "Pipeline allocation ceilings" do
  pipeline = Amber::Pipe::Pipeline.new

  before_each do
    pipeline = Amber::Pipe::Pipeline.new
    Amber::Server.router.draw :web do
      get "/allocation-ceilings/:id", AllocationCeilingController, :show
      post "/allocation-ceilings", AllocationCeilingController, :create
    end
    pipeline.build :web do
    end
    pipeline.prepare_pipelines
  end

  it "answers GET /allocation-ceilings/42 within its ceiling" do
    raw = "GET /allocation-ceilings/42 HTTP/1.1\r\nHost: example.com\r\n\r\n"
    send_through(pipeline, raw).should eq 200

    expect_allocation_under(PIPELINE_GET_CEILING, "pipeline GET /allocation-ceilings/42", calls: 256) do
      send_through(pipeline, raw)
    end
  end

  describe "max_form_body_bytes" do
    context "at the boundary: a form body of max_form_body_bytes" do
      it "is answered 200 within its ceiling" do
        raw = form_post_bytes(PIPELINE_FORM_LIMIT)
        send_through(pipeline, raw, PIPELINE_FORM_LIMIT).should eq 200

        expect_allocation_under(PIPELINE_FORM_LIMIT_CEILING, "pipeline POST, #{PIPELINE_FORM_LIMIT}-byte form at max_form_body_bytes") do
          send_through(pipeline, raw, PIPELINE_FORM_LIMIT)
        end
      end
    end

    context "just past the boundary: a form body of max_form_body_bytes + 1" do
      it "is answered 400 within its own ceiling" do
        raw = form_post_bytes(PIPELINE_FORM_LIMIT + 1)
        response = response_to(pipeline, raw, PIPELINE_FORM_LIMIT)
        response.status_code.should eq 400
        response.body.should eq "Request parameters exceed the max_form_body_bytes limit of #{PIPELINE_FORM_LIMIT}."

        expect_allocation_under(PIPELINE_FORM_REFUSED_CEILING, "pipeline POST, #{PIPELINE_FORM_LIMIT + 1}-byte form refused") do
          send_through(pipeline, raw, PIPELINE_FORM_LIMIT)
        end
      end
    end

    context "no lower bound: an empty form body is a valid form with no fields" do
      it "is answered 200" do
        send_through(pipeline, form_post_bytes(0), PIPELINE_FORM_LIMIT).should eq 200
      end
    end
  end
end
