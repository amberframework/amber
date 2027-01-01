require "../../spec_helper"
require "../../support/plain_log"

# What a failing database driver might say: none of it may reach a client
# outside development.
private SECRET = %(connection to "db.internal:5432" failed for user "amber" <password=hunter2>)

private PUBLIC_MESSAGE = "The server could not answer this request."
private REQUEST_ID     = /[0-9a-f]{32}/

# The three formats an error page has, by the `Accept` value that selects each.
private LIST_OF_ACCEPTS = {"application/json", "text/html", "text/plain"}

private class BadRequestAnsweredAs < Amber::Exceptions::BadRequest
  def initialize(@status_code : Int32)
    super(SECRET)
    @status_code = status_code
  end
end

private class ErrorOfTheApplication < Amber::Exceptions::Base
end

private class ErrorWithAnyStatus < Amber::Exceptions::Base
  def initialize(@status_code : Int32, message : String? = SECRET)
    super(message)
  end
end

private struct ServerFaultSpecSocket < Amber::WebSockets::ClientSocket
end

# A route constraint that fails while it checks the request.
private class FailingConstraint
  include Amber::Router::Constraint

  def initialize(@exception : Exception)
  end

  def matches?(request : HTTP::Request) : Bool
    raise @exception
  end
end

private def in_environment(environment : Symbol, &) : Nil
  Amber.env = environment
  yield
ensure
  Amber.env = :test
end

private def answer_to(exception : Exception, accept : String? = nil) : HTTP::Client::Response
  Amber::Server.router.draw :web { get "/", HelloController, :index }
  pipe = Amber::Pipe::Error.new
  pipe.next = ->(_context : HTTP::Server::Context) : Nil { raise exception }
  headers = HTTP::Headers.new
  headers["Accept"] = accept if accept
  PlainLog.request(pipe, HTTP::Request.new("GET", "/", headers))
end

private def request_id_in(text : String) : String
  text[REQUEST_ID]? || fail("no request id in #{text.inspect}")
end

describe Amber::Pipe::Error do
  describe "a server fault outside development" do
    {:production, :test}.each do |environment|
      it "answers a fixed text and a request id in every format in #{environment}" do
        in_environment(environment) do
          json = answer_to(Exception.new(SECRET), "application/json")
          json.status_code.should eq 500
          json.headers["Content-Type"].should eq "application/json"
          json.body.should eq %({"error":"#{PUBLIC_MESSAGE}","request_id":"#{request_id_in(json.body)}"})

          html = answer_to(Exception.new(SECRET), "text/html")
          html.status_code.should eq 500
          html.headers["Content-Type"].should eq "text/html"
          html.body.should eq "<html><body><pre>#{PUBLIC_MESSAGE}\nRequest ID: #{request_id_in(html.body)}</pre></body></html>"

          {"text/plain", "*/*", "", nil}.each do |accept|
            text = answer_to(Exception.new(SECRET), accept)
            text.status_code.should eq 500
            text.headers["Content-Type"].should eq "text/plain"
            text.body.should eq "#{PUBLIC_MESSAGE}\nRequest ID: #{request_id_in(text.body)}"
          end
        end
      end
    end

    it "gives the same answer for a missing, an empty and a 64 KiB message" do
      in_environment(:production) do
        {nil, "", "x" * 65_536}.each do |message|
          LIST_OF_ACCEPTS.each do |accept|
            body = answer_to(Exception.new(message), accept).body
            body.should contain(PUBLIC_MESSAGE)
            body.bytesize.should be < 200
          end
        end
      end
    end

    it "hides the message of Amber's own server errors and of the application's" do
      in_environment(:production) do
        {
          Amber::Exceptions::Validator::InvalidParam.new("secret_param"),
          Amber::Exceptions::Controller::Redirect.new("https://secret.example/"),
          Amber::Exceptions::InvalidSignature.new("secret"),
          ErrorOfTheApplication.new("secret"),
          KeyError.new("secret"),
        }.each do |exception|
          LIST_OF_ACCEPTS.each do |accept|
            response = answer_to(exception, accept)
            response.status_code.should eq 500
            response.body.should_not contain("secret")
            response.body.should contain(PUBLIC_MESSAGE)
          end
        end
      end
    end

    it "logs the whole exception once, with the id of the page and the cause" do
      in_environment(:production) do
        LIST_OF_ACCEPTS.each do |accept|
          exception = Exception.new(SECRET, cause: IO::Error.new("socket closed"))
          ::Log.capture("*", :debug) do |logs|
            id = request_id_in(answer_to(exception, accept).body)
            logs.check(:error, "Error 500 - GET / - Request ID: #{id}")
            logs.entry.exception.should be exception
            logs.empty
          end
        end
      end
    end

    it "gives each answer an id of its own and takes none from the request" do
      in_environment(:production) do
        ids = Array.new(3) { request_id_in(answer_to(Exception.new(SECRET)).body) }
        ids.uniq.size.should eq 3

        Amber::Server.router.draw :web { get "/", HelloController, :index }
        pipe = Amber::Pipe::Error.new
        pipe.next = ->(_context : HTTP::Server::Context) : Nil { raise SECRET }
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"X-Request-ID" => "chosen-by-the-client"})
        create_request_and_return_io(pipe, request).body.should_not contain("chosen-by-the-client")
      end
    end

    context "at the boundary: a refused request with status 499" do
      it "keeps the message, which the code that refused the request wrote" do
        in_environment(:production) do
          answer_to(BadRequestAnsweredAs.new(499)).body.should eq SECRET
          response = answer_to(Amber::Schema::RequestParseError.new("Malformed body", http_status: 499))
          {response.status_code, response.body}.should eq({499, "Malformed body"})
        end
      end
    end

    context "just past the boundary: status 500 and above" do
      {500, 503, 599}.each do |status_code|
        it "answers #{status_code} with the fixed text and logs the exception" do
          in_environment(:production) do
            {
              BadRequestAnsweredAs.new(status_code),
              Amber::Schema::RequestParseError.new(SECRET, http_status: status_code),
            }.each do |exception|
              LIST_OF_ACCEPTS.each do |accept|
                ::Log.capture("*", :error) do |logs|
                  response = answer_to(exception, accept)
                  response.status_code.should eq status_code
                  response.body.should_not contain("hunter2")
                  logs.check(:error, "Error #{status_code} - GET / - Request ID: #{request_id_in(response.body)}")
                  logs.entry.exception.should be exception
                end
              end
            end
          end
        end
      end
    end

    it "keeps the messages of the refusals Amber answers with a 4xx" do
      in_environment(:production) do
        {
          {Amber::Exceptions::Forbidden.new(nil), 403, "Action is Forbidden."},
          {Amber::Exceptions::BadRequest.new("Invalid JSON request document."), 400, "Invalid JSON request document."},
          {Amber::Exceptions::UnsupportedCharset.new, 415, "The request body's declared charset is not supported"},
          {Amber::Exceptions::RouteNotFound.new(HTTP::Request.new("GET", "/nowhere")), 404, "The request was not found. GET - /nowhere"},
        }.each do |exception, status_code, message|
          text = answer_to(exception)
          {text.status_code, text.body}.should eq({status_code, message})
          answer_to(exception, "application/json").body.should eq({"error": message}.to_json)
          answer_to(exception, "text/html").body.should eq "<html><body><pre>#{HTML.escape(message)}</pre></body></html>"
        end
      end
    end
  end

  describe "a server fault in development" do
    it "shows the exception in every format and logs it with a request id" do
      in_environment(:development) do
        ::Log.capture("*", :error) do |logs|
          answer_to(Exception.new(SECRET)).body.should eq SECRET
          logs.check(:error, /\AError 500 - GET \/ - Request ID: [0-9a-f]{32}\z/)
        end
        answer_to(Exception.new(SECRET), "application/json").body.should eq({"error": SECRET}.to_json)
        page = answer_to(Exception.new(SECRET), "text/html").body
        page.should contain("db.internal:5432")
        page.should contain("&lt;password=hunter2&gt;")
      end
    end
  end

  describe "a failure before any pipe ran" do
    it "answers the fixed text and logs the exception when its status is a 5xx" do
      in_environment(:production) do
        Amber::Server.router.draw :web { get "/", HelloController, :index }
        {500, 503}.each do |status_code|
          exception = Amber::Schema::RequestParseError.new(SECRET, http_status: status_code)
          pipeline = Amber::Pipe::Pipeline.new
          pipeline.build(:web) { plug RaisesFromAPipe.new(exception) }
          pipeline.prepare_pipelines
          ::Log.capture("*", :error) do |logs|
            response = PlainLog.request(pipeline, HTTP::Request.new("GET", "/"))
            response.status_code.should eq status_code
            response.body.should eq "#{PUBLIC_MESSAGE}\nRequest ID: #{request_id_in(response.body)}"
            logs.check(:error, "Error #{status_code} - GET / - Request ID: #{request_id_in(response.body)}")
          end
        end
      end
    end

    it "answers a WebSocket handshake the same way" do
      in_environment(:production) do
        {500, 503}.each do |status_code|
          exception = Amber::Schema::RequestParseError.new(SECRET, http_status: status_code)
          Amber::Server.router.draw :web do
            constraint(FailingConstraint.new(exception)) { websocket "/server-fault-socket-#{status_code}", ServerFaultSpecSocket }
          end
          pipeline = Amber::Pipe::Pipeline.new
          pipeline.build(:web) { plug Amber::Pipe::Error.new }
          pipeline.prepare_pipelines
          request = HTTP::Request.new("GET", "/server-fault-socket-#{status_code}", HTTP::Headers{
            "Host" => "ours.example", "Connection" => "Upgrade", "Upgrade" => "websocket",
            "Sec-WebSocket-Version" => "13", "Sec-WebSocket-Key" => "dGhlIHNhbXBsZSBub25jZQ==",
          })
          ::Log.capture("*", :error) do |logs|
            response = PlainLog.request(pipeline, request)
            response.status_code.should eq status_code
            response.body.should eq "#{PUBLIC_MESSAGE}\nRequest ID: #{request_id_in(response.body)}"
            logs.check(:error, "Error #{status_code} - GET /server-fault-socket-#{status_code} - Request ID: #{request_id_in(response.body)}")
            logs.entry.exception.should be exception
          end
        end
      end
    end

    {Exception.new(SECRET), KeyError.new(SECRET), IO::Error.new(SECRET)}.each do |exception|
      it "answers 500 when a route constraint raises #{exception.class}, and logs it once" do
        in_environment(:production) do
          path = "/constrained-by-a-failure-#{exception.class.name.gsub("::", "-")}"
          Amber::Server.router.draw :web do
            constraint(FailingConstraint.new(exception)) { get path, HelloController, :index }
          end
          pipeline = Amber::Pipe::Pipeline.new
          pipeline.build(:web) { plug Amber::Pipe::Error.new }
          pipeline.prepare_pipelines
          ::Log.capture("*", :error) do |logs|
            response = PlainLog.request(pipeline, HTTP::Request.new("GET", path))
            response.status_code.should eq 500
            response.body.should eq "#{PUBLIC_MESSAGE}\nRequest ID: #{request_id_in(response.body)}"
            logs.check(:error, "Error 500 - GET #{path} - Request ID: #{request_id_in(response.body)}")
            logs.entry.exception.should be exception
            logs.empty
          end
        end
      end
    end

    it "leaves a client error to the HTTP server, which closes the connection" do
      Amber::Server.router.draw :web do
        constraint(FailingConstraint.new(HTTP::Server::ClientError.new("gone"))) { get "/constrained-by-a-client-error", HelloController, :index }
      end
      pipeline = Amber::Pipe::Pipeline.new
      pipeline.build(:web) { plug Amber::Pipe::Error.new }
      pipeline.prepare_pipelines
      expect_raises(HTTP::Server::ClientError, "gone") do
        create_request_and_return_io(pipeline, HTTP::Request.new("GET", "/constrained-by-a-client-error"))
      end
    end

    it "leaves the fault of a pipe, after routing, to whoever is outside the pipeline" do
      Amber::Server.router.draw :web { get "/", HelloController, :index }
      pipeline = Amber::Pipe::Pipeline.new
      pipeline.build(:web) { plug RaisesFromAPipe.new(KeyError.new("from a pipe")) }
      pipeline.prepare_pipelines
      expect_raises(KeyError, "from a pipe") { create_request_and_return_io(pipeline, HTTP::Request.new("GET", "/")) }
    end

    it "keeps the message of a 400" do
      in_environment(:production) do
        Amber::Server.router.draw :web { get "/", HelloController, :index }
        pipeline = Amber::Pipe::Pipeline.new
        pipeline.build(:web) { plug RaisesFromAPipe.new(Amber::Schema::RequestParseError.new("Malformed body")) }
        pipeline.prepare_pipelines
        response = create_request_and_return_io(pipeline, HTTP::Request.new("GET", "/"))
        {response.status_code, response.body}.should eq({400, "Malformed body"})
      end
    end
  end
end

private class RaisesFromAPipe
  include HTTP::Handler

  def initialize(@exception : Exception)
  end

  def call(context : HTTP::Server::Context)
    raise @exception
  end
end

# An error page of an application's own, written over the page methods.
private class ErrorPageOfTheApplication < Amber::Controller::Error
  def internal_server_error
    "Sorry, please quote #{request_id}"
  end

  def not_found
    response_format
  end
end

# One written before this rule, that still passes on what `response_format` gives.
private class ErrorPageThatUsesResponseFormat < Amber::Controller::Error
  def internal_server_error
    response_format
  end
end

private def context_with_status(status_code : Int32) : HTTP::Server::Context
  context = create_context(HTTP::Request.new("GET", "/"))
  context.response.status_code = status_code
  context
end

# An application's page as the security guide shows it: the class reopened. The
# default stays in place while no page is set.
class Amber::Controller::Error
  class_property page_of_the_application : Proc(Amber::Controller::Error, String)?

  def internal_server_error
    page = @@page_of_the_application
    page ? page.call(self) : super
  end
end

private def with_application_page(page : Proc(Amber::Controller::Error, String), &) : Nil
  Amber::Controller::Error.page_of_the_application = page
  in_environment(:production) { yield }
ensure
  Amber::Controller::Error.page_of_the_application = nil
end

describe Amber::Controller::Error do
  it "sends an application's own page, with the id that is in the log" do
    with_application_page(->(page : Amber::Controller::Error) { "Please quote #{page.request_id}" }) do
      ::Log.capture("*", :error) do |logs|
        response = answer_to(Exception.new(SECRET))
        id = request_id_in(response.body)
        {response.status_code, response.body}.should eq({500, "Please quote #{id}"})
        logs.check(:error, "Error 500 - GET / - Request ID: #{id}")
      end
    end
  end

  it "logs the first exception when an application's own page raises too" do
    first_exception = Exception.new(SECRET)
    with_application_page(->(_page : Amber::Controller::Error) : String { raise "no template" }) do
      ::Log.capture("*", :error) do |logs|
        expect_raises(Exception, "no template") { answer_to(first_exception) }
        logs.check(:error, /\AError 500 - GET \/ - Request ID: /)
        logs.entry.exception.should be first_exception
      end
    end
  end

  it "gives an application's own page the request id, the same one at every call" do
    in_environment(:production) do
      page = ErrorPageOfTheApplication.new(context_with_status(500), Exception.new(SECRET))
      page.request_id.should match(/\A[0-9a-f]{32}\z/)
      page.internal_server_error.should eq "Sorry, please quote #{page.request_id}"
      page.request_id.should eq page.request_id
    end
  end

  it "covers an application's page that passes on the default answer" do
    in_environment(:production) do
      page = ErrorPageThatUsesResponseFormat.new(context_with_status(500), Exception.new(SECRET))
      page.internal_server_error.should eq "#{PUBLIC_MESSAGE}\nRequest ID: #{page.request_id}"
    end
  end

  it "keeps the message for a status the application chose below 500" do
    in_environment(:production) do
      ErrorPageOfTheApplication.new(context_with_status(404), Exception.new("No such pet")).not_found.should eq "No such pet"
    end
  end

  it "hides the message from internal_server_error before the status is set" do
    in_environment(:production) do
      Amber::Controller::Error.new(context_with_status(200), Exception.new(SECRET))
        .internal_server_error.to_s.should_not contain("hunter2")
    end
  end
end

describe Amber::Exceptions::Base do
  describe "#set_response" do
    context "at the boundary: status 499" do
      it "writes the message" do
        in_environment(:production) { written_by(ErrorWithAnyStatus.new(499)).should eq({499, SECRET}) }
      end
    end

    context "just past the boundary: status 500" do
      it "writes the fixed text outside development and logs the error with the id" do
        in_environment(:production) do
          error = ErrorWithAnyStatus.new(500)
          ::Log.capture("*", :error) do |logs|
            status_code, body = written_by(error)
            status_code.should eq 500
            body.should eq "#{PUBLIC_MESSAGE}\nRequest ID: #{request_id_in(body)}"
            logs.check(:error, "Error 500 - Request ID: #{request_id_in(body)}")
            logs.entry.exception.should be error
          end
        end
      end

      it "writes the message in development" do
        in_environment(:development) { written_by(ErrorWithAnyStatus.new(500)).should eq({500, SECRET}) }
      end
    end
  end
end

private def written_by(error : Amber::Exceptions::Base) : {Int32, String}
  io = IO::Memory.new
  response = HTTP::Server::Response.new(io)
  error.set_response(response)
  response.close
  received = HTTP::Client::Response.from_io(io.rewind)
  {received.status_code, received.body}
end

require "../../support/helpers/fiber_allocation_helper"

describe Amber::Pipe::Error do
  describe "log text in request specs" do
    # The first two values are the process and Amber color settings. Only
    # an ordinary request with both enabled gets a yellow warning.
    {
      {true, true, "\e[33mError 400 - GET /\e[39m"},
      {true, false, "Error 400 - GET /"},
      {false, true, "Error 400 - GET /"},
      {false, false, "Error 400 - GET /"},
    }.each do |process_color, amber_color, app_warning|
      context "with Colorize=#{process_color}, Amber=#{amber_color}" do
        around_each do |example|
          logging = Amber.settings.logging
          previous_process_color = Colorize.enabled?
          previous_amber_color = logging.colorize
          begin
            Colorize.enabled = process_color
            logging.colorize = amber_color
            example.run
          ensure
            logging.colorize = previous_amber_color
            Colorize.enabled = previous_process_color
          end
        end

        it "compares the plain warning and preserves app color" do
          fault = Amber::Exceptions::BadRequest.new("Invalid request")
          ::Log.capture("error", :warn) do |logs|
            answer_to(fault).status_code.should eq 400_u16
            logs.next(:warn, "Error 400 - GET /")
            Colorize.enabled?.should eq process_color
            Amber.settings.logging.colorize.should eq amber_color

            pipe = Amber::Pipe::Error.new
            pipe.next = ->(_context : HTTP::Server::Context) { raise fault }
            create_request_and_return_io(pipe, HTTP::Request.new("GET", "/")).status_code.should eq 400_u16
            logs.next(:warn, app_warning)
            logs.empty
          end
        end

        it "restores the previous color after a nested request and a client disconnect" do
          logging = Amber.settings.logging
          logging.colorize.should eq amber_color
          disconnected = HTTP::Server::ClientError.new("gone")
          pipe = Amber::Pipe::Base.new
          pipe.next = ->(_context : HTTP::Server::Context) {
            logging.colorize.should be_false
            Colorize.enabled?.should eq process_color
            answer_to(Amber::Exceptions::BadRequest.new("Invalid request")).status_code.should eq 400_u16
            logging.colorize.should be_false
            raise disconnected
          }

          expect_raises(HTTP::Server::ClientError, "gone") do
            PlainLog.request(pipe, HTTP::Request.new("GET", "/"))
          end.should be disconnected
          logging.colorize.should eq amber_color
          Colorize.enabled?.should eq process_color
        end
      end
    end

    it "adds no allocations to a request with a plain log" do
      pipe = Amber::Pipe::Base.new
      pipe.next = ->(_context : HTTP::Server::Context) { }
      request = HTTP::Request.new("GET", "/")
      create_request_and_return_io(pipe, request)
      PlainLog.request(pipe, request)

      ordinary = bytes_requested_by_current_fiber { create_request_and_return_io(pipe, request) }
      plain = bytes_requested_by_current_fiber { PlainLog.request(pipe, request) }
      ordinary.should_not eq 0_u64
      plain.should eq ordinary
    end
  end
end
