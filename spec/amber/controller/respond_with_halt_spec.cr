require "../../spec_helper"

private OVERWRITE_LINE = "Setting response status_code would overwrite previous value"

private class HaltingResponsesController < Amber::Controller::Base
  def written_body : String?
    context.content
  end

  def has_halted? : Bool
    context.halted?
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

  def halt_with_text_in_the_block(status : Int32, text : String?)
    respond_with(201) do
      html { halt!(status, text) }
    end
  end

  def halt_then_return_text
    respond_with(201) do
      html do
        halt!(403, "halted")
        "<h1>Pet</h1>"
      end
    end
  end

  def halt_beside_and_inside_the_formats
    respond_with do
      halt!(401, "beside")
      html { halt!(403, "inside") }
    end
  end

  def halt_in_a_nested_answer
    respond_with(201) do
      html do
        respond_with(202) { html { halt!(403, "halted") } }
      end
    end
  end

  def halt_then_nest
    respond_with(201) do
      html do
        halt!(401, "halted")
        respond_with { html %(<a href="/login">Sign in</a>) }
        "unused"
      end
    end
  end

  def halt_beside_the_formats
    respond_with do
      halt!(401, "halted")
      html "<h1>Sign in</h1>"
    end
  end

  def halt_then_set_response(halted_status : Int32, answer_status : Int32 = 200)
    respond_with(201) do
      html do
        halt!(halted_status, "halted")
        set_response("<h1>Sign in</h1>", answer_status)
        "unused"
      end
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

  def halt_with_text(status : Int32, text : String?, declared_status : Int32)
    respond_with(declared_status) do
      halt!(status, text)
      html "<h1>Pet</h1>"
    end
  end

  def halt_in_every_format
    respond_with do
      html { halt!(403, "halted") }
      json { halt!(403, "halted") }
      xml { halt!(403, "halted") }
      js { halt!(403, "halted") }
      text { halt!(403, "halted") }
      markdown { halt!(403, "halted") }
    end
  end

  def set_response_without_a_status(declared_status : Int32)
    respond_with(declared_status) do
      set_response("made")
      html "<h1>Pet</h1>"
    end
  end

  def show_pet(declared_status : Int32 = 200) : String
    respond_with(declared_status) { html "<h1>Pet</h1>" }
    "<h1>Pet</h1>"
  end

  def nest(outer_status : Int32, inner_status : Int32 = 200)
    respond_with(outer_status) do
      html { show_pet(inner_status) }
    end
  end

  def nest_an_unacceptable_answer
    respond_with(201) do
      html do
        respond_with { json %({"name":"Rex"}) }
        "<h1>Pet</h1>"
      end
    end
  end

  def halt_beside_a_nested_answer
    respond_with do
      halt!(401, "halted")
      html { show_pet }
    end
  end

  def raise_in_the_block(halts_first : Bool)
    respond_with do
      html do
        halt!(403, "halted") if halts_first
        failing_body
      end
    end
  end

  private def failing_body : String
    raise "the pet ran away"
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

  def halt_then_rescue_a_nested_answer
    respond_with(201) do
      html do
        halt!(401, "halted")
        begin
          respond_with { html { failing_body } }
        rescue
          "unused"
        end
      end
    end
  end
end

private def halting_controller(accept : String = "text/html", path : String = "/session") : HaltingResponsesController
  request = HTTP::Request.new("GET", path, HTTP::Headers{"Accept" => accept})
  HaltingResponsesController.new(create_context(request))
end

# Runs the block and returns every line *source* logged meanwhile, at any level.
private def logged_lines(source : String = "amber.controller.helpers.responders", &) : Array(String)
  backend = Log::MemoryBackend.new
  Log.builder.bind(source, :trace, backend)
  begin
    yield
  ensure
    Log.builder.unbind(source, :trace, backend)
  end
  backend.entries.map { |entry| "#{entry.severity}: #{entry.message}" }
end

describe "a halt inside a respond_with block" do
  it "keeps the redirect's status and Location, and logs nothing" do
    controller = halting_controller
    logged_lines { controller.sign_in }.should be_empty
    controller.response.status_code.should eq 302
    controller.response.headers["Location"]?.should eq "/login"
    controller.response.headers["Content-Type"]?.should eq "text/plain"
    controller.written_body.should eq "Redirecting to /login"
  end

  it "answers the other format with its own status and logs nothing" do
    controller = halting_controller("application/json")
    logged_lines { controller.sign_in }.should be_empty
    controller.response.status_code.should eq 200
    controller.response.headers["Location"]?.should be_nil
    controller.written_body.should eq %({"redirect_url":"/login"})
  end

  context "at the boundary: the smallest and largest redirect status" do
    {300, 308}.each do |status|
      it "keeps #{status}" do
        controller = halting_controller
        logged_lines { controller.redirect_with(status) }.should be_empty
        controller.response.status_code.should eq status
        controller.response.headers["Location"]?.should eq "/login"
      end
    end
  end

  context "just past the boundary: a status that is no redirect" do
    {299, 309}.each do |status|
      it "raises for #{status} and leaves the response alone" do
        controller = halting_controller
        lines = logged_lines do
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
    logged_lines { controller.halt_with(403, declared_status: 201) }.should be_empty
    controller.response.status_code.should eq 403
  end

  it "sends the halt's own body over the text the block returns" do
    controller = halting_controller
    logged_lines { controller.halt_then_return_text.should eq "halted" }.should be_empty
    controller.response.status_code.should eq 403
    controller.response.headers["Content-Type"]?.should eq "text/plain"
    controller.written_body.should eq "halted"
  end

  it "sends the body and type of a set_response after a halt in the same block, keeps the halt's status and logs the line once" do
    controller = halting_controller
    logged_lines { controller.halt_then_set_response(401) }.should eq ["Error: #{OVERWRITE_LINE}"]
    controller.response.status_code.should eq 401
    controller.response.headers["Content-Type"]?.should eq "text/html"
    controller.written_body.should eq "<h1>Sign in</h1>"
  end

  it "logs nothing for a set_response after a halt with status 200" do
    controller = halting_controller
    logged_lines { controller.halt_then_set_response(200) }.should be_empty
    controller.response.status_code.should eq 200
    controller.response.headers["Content-Type"]?.should eq "text/html"
    controller.written_body.should eq "<h1>Sign in</h1>"
  end

  it "sends the status of a set_response after a halt with status 200 and logs nothing" do
    controller = halting_controller
    logged_lines { controller.halt_then_set_response(200, answer_status: 410) }.should be_empty
    controller.response.status_code.should eq 410
    controller.written_body.should eq "<h1>Sign in</h1>"
  end

  it "sends the halt inside the block when another one came before it" do
    controller = halting_controller
    logged_lines { controller.halt_beside_and_inside_the_formats }.should be_empty
    controller.response.status_code.should eq 403
    controller.written_body.should eq "inside"
  end

  it "sends the halt of a nested respond_with" do
    controller = halting_controller
    logged_lines { controller.halt_in_a_nested_answer }.should be_empty
    controller.response.status_code.should eq 403
    controller.response.headers["Content-Type"]?.should eq "text/plain"
    controller.written_body.should eq "halted"
  end

  it "sends the nested answer that follows a halt in the same block" do
    controller = halting_controller
    logged_lines { controller.halt_then_nest }.should be_empty
    controller.response.status_code.should eq 401
    controller.written_body.should eq %(<a href="/login">Sign in</a>)
  end

  it "sends the halt when the block rescues a nested answer that raised" do
    controller = halting_controller
    logged_lines { controller.halt_then_rescue_a_nested_answer }.should be_empty
    controller.response.status_code.should eq 401
    controller.response.headers["Content-Type"]?.should eq "text/plain"
    controller.written_body.should eq "halted"
  end

  context "at the boundary: a halt! in the block with an empty body or none" do
    {"", nil}.each do |text|
      it "sends #{text.inspect} and keeps the status" do
        controller = halting_controller
        logged_lines { controller.halt_with_text_in_the_block(204, text) }.should be_empty
        controller.response.status_code.should eq 204
        controller.written_body.should eq text
      end
    end
  end

  it "keeps a 200 that halt! chose over the one respond_with was given" do
    controller = halting_controller
    logged_lines { controller.halt_with(200, declared_status: 201) }.should be_empty
    controller.response.status_code.should eq 200
  end

  it "keeps the status of a halt! beside the formats" do
    controller = halting_controller
    logged_lines { controller.halt_beside_the_formats }.should be_empty
    controller.response.status_code.should eq 401
    controller.written_body.should eq "<h1>Sign in</h1>"
  end

  it "keeps the status and the body of a halt! when no format is acceptable" do
    {200, 401}.each do |status|
      controller = halting_controller("application/json")
      logged_lines { controller.halt_with_text(status, "halted", declared_status: 201) }.should be_empty
      controller.response.status_code.should eq status
      controller.response.headers["Content-Type"]?.should eq "text/plain"
      controller.written_body.should eq "halted"
    end
  end

  context "at the boundary: a halt! without a body" do
    {200, 204}.each do |status|
      it "keeps #{status} over the one respond_with was given" do
        controller = halting_controller
        logged_lines { controller.halt_with_text(status, nil, declared_status: 201) }.should be_empty
        controller.response.status_code.should eq status
        controller.written_body.should eq "<h1>Pet</h1>"
      end

      it "keeps #{status} and no body when no format is acceptable" do
        controller = halting_controller("application/json")
        logged_lines { controller.halt_with_text(status, nil, declared_status: 201) }.should be_empty
        controller.response.status_code.should eq status
        controller.written_body.should be_nil
      end
    end
  end

  {
    "text/html"        => ".html",
    "application/json" => ".json",
    "application/xml"  => ".xml",
    "text/javascript"  => ".js",
    "text/plain"       => ".text",
    "text/markdown"    => ".md",
  }.each do |media_type, extension|
    it "sends the halt's status and body in the #{media_type} block, chosen by Accept or by #{extension}" do
      {halting_controller(media_type), halting_controller("image/png", "/session#{extension}")}.each do |controller|
        logged_lines { controller.halt_in_every_format }.should be_empty
        controller.response.status_code.should eq 403
        controller.response.headers["Content-Type"]?.should eq "text/plain"
        controller.written_body.should eq "halted"
      end
    end
  end

  it "keeps the status over a nested respond_with" do
    controller = halting_controller
    logged_lines { controller.halt_beside_a_nested_answer }.should be_empty
    controller.response.status_code.should eq 401
    controller.written_body.should eq "<h1>Pet</h1>"
  end

  it "keeps the status of a halt! before respond_with" do
    controller = halting_controller
    logged_lines { controller.halt_then_respond }.should be_empty
    controller.response.status_code.should eq 401
    controller.written_body.should eq "<h1>Pet</h1>"
  end

  it "lets a redirect replace a status the action set before" do
    controller = halting_controller
    logged_lines { controller.set_status_then_redirect }.should be_empty
    controller.response.status_code.should eq 302
    controller.response.headers["Location"]?.should eq "/login"
  end
end

describe "context.halted?" do
  it "is false before a halt and after a respond_with without one" do
    controller = halting_controller
    controller.has_halted?.should be_false
    controller.show_pet(201)
    controller.has_halted?.should be_false
  end

  it "is true after a halt! with status 200" do
    controller = halting_controller
    controller.halt_with(200, declared_status: 201)
    controller.has_halted?.should be_true
  end

  it "is true after a redirect_to" do
    controller = halting_controller
    controller.sign_in
    controller.has_halted?.should be_true
  end
end

describe "two different statuses without a halt inside the respond_with block" do
  it "keeps the status the action set before and logs the line" do
    controller = halting_controller
    logged_lines { controller.set_status_then_respond }.should eq ["Error: #{OVERWRITE_LINE}"]
    controller.response.status_code.should eq 422
    controller.written_body.should eq "<h1>Pet</h1>"
  end

  it "keeps the status the block set by hand and logs the line" do
    controller = halting_controller
    logged_lines { controller.set_status_inside_the_block }.should eq ["Error: #{OVERWRITE_LINE}"]
    controller.response.status_code.should eq 422
  end

  it "keeps the status of a set_response inside the block and logs the line" do
    controller = halting_controller
    logged_lines { controller.set_response_inside_the_block }.should eq ["Error: #{OVERWRITE_LINE}"]
    controller.response.status_code.should eq 410
    controller.written_body.should eq "gone"
  end

  it "keeps the 406 of a nested respond_with and logs the line" do
    controller = halting_controller
    logged_lines { controller.nest_an_unacceptable_answer }.should eq ["Error: #{OVERWRITE_LINE}"]
    controller.response.status_code.should eq 406
    controller.written_body.should eq "<h1>Pet</h1>"
  end
end

describe "an answer inside the respond_with block that names no status" do
  it "leaves the declared status to respond_with" do
    controller = halting_controller
    logged_lines { controller.set_response_without_a_status(201) }.should be_empty
    controller.response.status_code.should eq 201
    controller.written_body.should eq "<h1>Pet</h1>"
  end

  it "leaves the 406 when no format is acceptable" do
    controller = halting_controller("application/json")
    logged_lines { controller.set_response_without_a_status(200) }.should be_empty
    controller.response.status_code.should eq 406
    controller.response.headers["Content-Type"]?.should eq "text/plain"
    controller.written_body.should eq "Response Not Acceptable."
  end

  it "leaves the outer status to the outer respond_with" do
    controller = halting_controller
    logged_lines { controller.nest(201) }.should be_empty
    controller.response.status_code.should eq 201
  end

  it "keeps the status of the inner respond_with under an outer one without a status" do
    controller = halting_controller
    logged_lines { controller.nest(200, 201) }.should eq ["Error: #{OVERWRITE_LINE}"]
    controller.response.status_code.should eq 201
  end
end

describe "an ordinary error inside a respond_with block" do
  {false, true}.each do |halts_first|
    it "answers 500 with one error line#{" after a halt!" if halts_first}" do
      request = HTTP::Request.new("GET", "/session", HTTP::Headers{"Accept" => "text/html"})
      context = create_context(request)
      Amber::Server.router.draw(:web) { get "/session", HelloController, :index }
      pipe = Amber::Pipe::Error.new
      pipe.next = ->(passed : HTTP::Server::Context) { HaltingResponsesController.new(passed).raise_in_the_block(halts_first); nil }

      lines = logged_lines("error") { pipe.call(context) }
      context.response.status_code.should eq 500
      lines.size.should eq 1
      lines.first.should start_with "Error: "
    end
  end
end
