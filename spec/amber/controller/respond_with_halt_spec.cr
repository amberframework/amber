require "log/spec"
require "../../spec_helper"

private OVERWRITE_LINE = "Setting response status_code would overwrite previous value"

private class HaltingResponsesController < Amber::Controller::Base
  def written_body : String?
    context.content
  end

  def sign_in
    respond_with do
      html { redirect_to "/login" }
      json { %({"redirect_url":"/login"}) }
    end
  end

  def redirect_with(status : Int32)
    respond_with do
      html { redirect_to "/login", status: status }
    end
  end

  def halt_with(halted_status : Int32, declared_status : Int32)
    respond_with(declared_status) do
      html { halt!(halted_status, "halted") }
    end
  end

  def halt_beside_the_formats
    respond_with do
      halt!(401, "halted")
      html "<h1>Sign in</h1>"
    end
  end

  def set_response_inside_the_block
    respond_with(201) do
      html do
        set_response("gone", status_code: 410)
        "gone"
      end
    end
  end

  def set_status_then_redirect
    response.status_code = 422
    respond_with do
      html { redirect_to "/login" }
    end
  end

  def set_status_then_respond
    response.status_code = 422
    respond_with(201) do
      html { "<h1>Pet</h1>" }
    end
  end

  def halt_then_respond
    halt!(401, "halted")
    respond_with(201) do
      html { "<h1>Pet</h1>" }
    end
  end

  def set_status_inside_the_block
    respond_with(201) do
      html do
        response.status_code = 422
        "<h1>Pet</h1>"
      end
    end
  end
end

private def halting_controller(accept : String = "text/html") : HaltingResponsesController
  request = HTTP::Request.new("GET", "/session", HTTP::Headers{"Accept" => accept})
  HaltingResponsesController.new(create_context(request))
end

# Runs the block and returns every line the responders logged meanwhile, at
# any level.
private def responder_lines(&) : Array(String)
  list_of_lines = [] of String
  Log.capture("amber.controller.helpers.responders", :trace) do |logs|
    yield
    list_of_lines = logs.@entries.map { |entry| "#{entry.severity}: #{entry.message}" }
    logs.clear
  end
  list_of_lines
end

describe "a halt inside a respond_with block" do
  it "keeps the redirect's status and Location, and logs nothing" do
    controller = halting_controller
    responder_lines { controller.sign_in }.should be_empty
    controller.response.status_code.should eq 302
    controller.response.headers["Location"]?.should eq "/login"
    controller.response.headers["Content-Type"]?.should eq "text/html"
  end

  it "answers the other format with its own status and logs nothing" do
    controller = halting_controller("application/json")
    responder_lines { controller.sign_in }.should be_empty
    controller.response.status_code.should eq 200
    controller.response.headers["Location"]?.should be_nil
    controller.written_body.should eq %({"redirect_url":"/login"})
  end

  context "at the boundary: the smallest and largest redirect status" do
    {300, 308}.each do |status|
      it "keeps #{status}" do
        controller = halting_controller
        responder_lines { controller.redirect_with(status) }.should be_empty
        controller.response.status_code.should eq status
        controller.response.headers["Location"]?.should eq "/login"
      end
    end
  end

  context "just past the boundary: a status that is no redirect" do
    {299, 309}.each do |status|
      it "raises for #{status} and leaves the response alone" do
        controller = halting_controller
        lines = responder_lines do
          expect_raises(ArgumentError, "Redirect status must be in 300..308, got #{status}") do
            controller.redirect_with(status)
          end
        end
        lines.should be_empty
        controller.response.status_code.should eq 200
        controller.response.headers["Location"]?.should be_nil
      end
    end
  end

  it "keeps the status of a halt! over the one respond_with was given" do
    controller = halting_controller
    responder_lines { controller.halt_with(403, declared_status: 201) }.should be_empty
    controller.response.status_code.should eq 403
  end

  it "keeps a 200 that halt! chose over the one respond_with was given" do
    controller = halting_controller
    responder_lines { controller.halt_with(200, declared_status: 201) }.should be_empty
    controller.response.status_code.should eq 200
  end

  it "keeps the status of a halt! beside the formats" do
    controller = halting_controller
    responder_lines { controller.halt_beside_the_formats }.should be_empty
    controller.response.status_code.should eq 401
    controller.written_body.should eq "<h1>Sign in</h1>"
  end

  it "keeps the status of a halt! beside the formats when none is acceptable" do
    controller = halting_controller("application/json")
    responder_lines { controller.halt_beside_the_formats }.should be_empty
    controller.response.status_code.should eq 401
    controller.response.headers["Content-Type"]?.should eq "text/plain"
    controller.written_body.should eq "Response Not Acceptable."
  end

  it "keeps the status of a set_response inside the block" do
    controller = halting_controller
    responder_lines { controller.set_response_inside_the_block }.should be_empty
    controller.response.status_code.should eq 410
    controller.written_body.should eq "gone"
  end

  it "lets a redirect replace a status the action set before" do
    controller = halting_controller
    responder_lines { controller.set_status_then_redirect }.should be_empty
    controller.response.status_code.should eq 302
    controller.response.headers["Location"]?.should eq "/login"
  end
end

describe "two different statuses without a halt inside the respond_with block" do
  it "keeps the status the action set before and logs the line" do
    controller = halting_controller
    responder_lines { controller.set_status_then_respond }.should eq ["Error: #{OVERWRITE_LINE}"]
    controller.response.status_code.should eq 422
    controller.written_body.should eq "<h1>Pet</h1>"
  end

  it "keeps the status of a halt! before respond_with and logs the line" do
    controller = halting_controller
    responder_lines { controller.halt_then_respond }.should eq ["Error: #{OVERWRITE_LINE}"]
    controller.response.status_code.should eq 401
    controller.written_body.should eq "<h1>Pet</h1>"
  end

  it "keeps the status the block set by hand and logs the line" do
    controller = halting_controller
    responder_lines { controller.set_status_inside_the_block }.should eq ["Error: #{OVERWRITE_LINE}"]
    controller.response.status_code.should eq 422
  end
end
