require "log/spec"
require "../../spec_helper"
require "../../support/plain_log"

private class ErrorOfAParserForTheLog < Exception
end

private alias LoggedException = Amber::Support::LoggedException

# Bytes that break a log line or steer a terminal, and what the log shows.
private LIST_OF_CONTROLS = {"\r" => "\\r", "\n" => "\\n", "\0" => "\\u0000", "\e" => "\\e", "\t" => "\\t", "\x7f" => "\\u007F"}

private def raised(exception : Exception) : Exception
  raise exception
rescue error
  error
end

private def lines_logged(& : ::Log ->) : Array(String)
  io = IO::Memory.new
  yield ::Log.new("error", ::Log::IOBackend.new(io, dispatcher: :sync), :debug)
  io.to_s.lines
end

private def registered_parser_answer(exception : Exception, path : String = "/logged-exception") : HTTP::Client::Response
  Amber::Schema::Parser::ParserRegistry.register_body_parser("application/x-logged-exception") { |_body| raise exception }
  Amber::Server.router.draw(:logged_exception) { post "/logged-exception", LoggedExceptionController, :create }
  pipeline = Amber::Pipe::Pipeline.new
  pipeline.build(:logged_exception) { plug Amber::Pipe::Error.new }
  pipeline.prepare_pipelines
  PlainLog.request(pipeline, HTTP::Request.new("POST", path, HTTP::Headers{"Content-Type" => "application/x-logged-exception"}, "x"))
ensure
  Amber::Schema::Parser::ParserRegistry.request_body_parsers.delete("application/x-logged-exception")
end

# What the log of a running application holds for the block, line by line.
private def lines_of_the_error_log(& : ->) : Array(String)
  io = IO::Memory.new
  backend = ::Log::IOBackend.new(io, dispatcher: :sync)
  ::Log.builder.bind("error", :debug, backend)
  begin
    yield
  ensure
    ::Log.builder.unbind("error", :debug, backend)
  end
  io.to_s.lines
end

private class LoggedExceptionSchema < Amber::Schema::Definition
  content_type "application/x-logged-exception"
  field :pet_name, String
end

class LoggedExceptionController < Amber::Controller::Base
  schema :create, LoggedExceptionSchema

  def create
    "created"
  end
end

describe LoggedException do
  describe ".for" do
    it "returns an exception without control characters as it is, with or without a message or a cause" do
      {Exception.new, Exception.new("caf\u00e9 \\n"), Exception.new("a", cause: Exception.new("b"))}.each do |exception|
        LoggedException.for(exception).should be exception
      end
    end

    LIST_OF_CONTROLS.each do |control, escape|
      it "writes #{control.inspect} as an escape in the message, and keeps the original" do
        exception = ErrorOfAParserForTheLog.new("a#{control}b")
        logged = LoggedException.for(exception).as(LoggedException)
        logged.message.should eq "a#{escape}b"
        logged.original.should be exception
      end

      it "writes #{control.inspect} as an escape in the message of a cause" do
        logged = LoggedException.for(Exception.new("a", cause: ErrorOfAParserForTheLog.new("b#{control}c")))
        logged.message.should eq "a"
        logged.cause.try(&.message).should eq "b#{escape}c"
      end
    end
  end

  it "gives a log backend the exception that was raised, its class and its cause through original" do
    cause = KeyError.new("b\nc")
    exception = Amber::Schema::MalformedBodyError.new("a\nb", cause: cause)
    ::Log.capture("error", :debug) do |logs|
      registered_parser_answer(exception).status_code.should eq 400
      logs.check(:warn, /\AMalformed request body/)
      logged = logs.entry.exception.as(LoggedException)
      logged.original.should be exception
      logged.original.message.should eq "a\nb"
      logged.original.cause.should be cause
      logged.cause.as(LoggedException).original.should be cause
    end
  end

  it "prints one line for each message, with the class and the backtrace of the original" do
    exception = raised(ErrorOfAParserForTheLog.new("a\n2026-12-23T12:00:00Z  ERROR - forged", cause: raised(KeyError.new("b\r\nc"))))
    lines = LoggedException.for(exception).inspect_with_backtrace.lines
    lines.first.should eq "a\\n2026-12-23T12:00:00Z  ERROR - forged (#{ErrorOfAParserForTheLog})"
    lines.should contain("Caused by: b\\r\\nc (KeyError)")
    (lines - ["a\\n2026-12-23T12:00:00Z  ERROR - forged (#{ErrorOfAParserForTheLog})", "Caused by: b\\r\\nc (KeyError)"]).each(&.should(start_with("  from ")))
    lines.size.should be > 3
  end

  it "prints as the original does when only the message differs" do
    exception = raised(KeyError.new("a\tb"))
    LoggedException.for(exception).inspect_with_backtrace.should eq exception.inspect_with_backtrace.sub("a\tb", "a\\tb")
  end
end

describe "text of a request in the log" do
  LIST_OF_CONTROLS.each do |control, escape|
    forged = "a#{control}2026-12-23T12:00:00Z  ERROR - forged"

    {Amber::Schema::MalformedBodyError.new(forged), KeyError.new(forged)}.each do |exception|
      it "holds #{control.inspect} from the message of a #{exception.class} as an escape" do
        lines = lines_of_the_error_log { registered_parser_answer(exception) }
        lines.count(&.includes?("forged")).should eq 1
        lines.find!(&.includes?("forged")).should start_with("a#{escape}2026")
        lines.join.should_not contain(control)
      end
    end

    it "holds #{control.inspect} from the _method parameter as an escape" do
      Amber::Server.router.draw(:logged_exception) { get "/logged-exception-page", LoggedExceptionController, :create }
      pipeline = Amber::Pipe::Pipeline.new
      pipeline.build(:logged_exception) { plug Amber::Pipe::Error.new }
      pipeline.prepare_pipelines
      lines = lines_of_the_error_log do
        PlainLog.request(pipeline, HTTP::Request.new("POST", "/nowhere?_method=#{URI.encode_www_form(forged)}")).status_code.should eq 404
      end
      lines.first.should end_with("Error 404 - A#{escape}2026-12-23T12:00:00Z  ERROR - FORGED /nowhere")
      lines.join.should_not contain(control)
    end
  end
end
