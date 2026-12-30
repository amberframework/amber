require "log/spec"
require "../../spec_helper"
require "../../support/helpers/fiber_allocation_helper"

# The escape `Logger.escape_control_characters` writes for *char*.
private def visible_escape(char : Char) : String
  case char
  when '\r' then "\\r"
  when '\n' then "\\n"
  when '\t' then "\\t"
  when '\e' then "\\e"
  else           "\\u%04X" % char.ord
  end
end

# Every C0 control, DEL and every C1 control.
private CONTROL_CHARACTERS = ((0x00..0x1F).to_a + (0x7F..0x9F).to_a).map(&.chr)

module Amber::Pipe
  private def self.requested_url_line(pipe : Logger) : String
    pipe.next = ->(_context : HTTP::Server::Context) { }
    context = create_context(HTTP::Request.new("GET", "/logger_spec"))
    line = ""
    Log.capture("*", :debug) do |logs|
      pipe.call(context)
      logs.check("the requested URL line") { |entry| entry.message.starts_with?("Requested Url: ") }
      line = logs.entry.message
    end
    line
  end

  # Sends *request* through a Logger that colors nothing, with *action* as
  # the controller, and returns every debug line it wrote.
  private def self.logged_lines(request : HTTP::Request, &action : HTTP::Server::Context -> Nil) : Array(String)
    pipe = Logger.new(filter: [] of String, skip: [] of String, colorize: false)
    pipe.next = action
    backend = ::Log::MemoryBackend.new
    ::Log.builder.bind("*", :debug, backend)
    begin
      pipe.call(create_context(request))
    ensure
      ::Log.builder.unbind("*", :debug, backend)
    end
    backend.entries.map(&.message)
  end

  private def self.logged_lines(request : HTTP::Request) : Array(String)
    logged_lines(request) { |_context| }
  end

  private def self.with_global_colorize(enabled : Bool, &)
    previous = Colorize.enabled?
    begin
      Colorize.enabled = enabled
      yield
    ensure
      Colorize.enabled = previous
    end
  end

  describe Logger do
    before_all do
      Amber::Server.router.draw :web do
        get "/logger_spec", HelloController, :world
      end
    end

    describe "#initialize" do
      it "leaves the process-wide Colorize flag as the app set it" do
        with_global_colorize(false) do
          Logger.new(colorize: true)

          Colorize.enabled?.should be_false
        end
      end

      it "takes its colorize default from the logging settings" do
        with_global_colorize(true) do
          line = requested_url_line(Logger.new)

          line.includes?("\e[").should eq Amber.settings.logging.colorize
        end
      end
    end

    describe "#call" do
      it "allocates nothing when the level filters every line out" do
        pipe = Logger.new(colorize: false)
        pipe.next = ->(_context : HTTP::Server::Context) { }
        context = create_context(HTTP::Request.new("GET", "/logger_spec?page=2", HTTP::Headers{"Cookie" => "a=b"}))
        Log.capture("*", :info) do |logs|
          pipe.call(context)
          allocated = bytes_requested_by_current_fiber do
            100.times { pipe.call(context) }
          end
          allocated.should eq 0
          logs.empty
        end
      end

      it "writes the request, header, cookie and param lines at debug level" do
        pipe = Logger.new(filter: ["password"], skip: ["Host"], colorize: false)
        pipe.next = ->(_context : HTTP::Server::Context) { }
        request = HTTP::Request.new("GET", "/logger_spec?page=2&password=secret",
          HTTP::Headers{"Host" => "example.com", "Accept" => "text/html", "Cookie" => "flavor=oat"})
        Log.capture("*", :debug) do |logs|
          pipe.call(create_context(request))
          logs.check(:debug, /^Started /)
          logs.check(:debug, /^Status: 200 Method: GET Pipeline: /)
          logs.check(:debug, "Requested Url: /logger_spec?page=2&password=secret")
          logs.check(:debug, /^Time Elapsed: /)
          logs.check(:debug, %(Accept: ["text/html"]))
          logs.check(:debug, /^flavor: /)
          logs.check(:debug, "page: 2")
          logs.check(:debug, "password: FILTERED")
        end
      end

      it "logs plain text when colorize is false" do
        with_global_colorize(true) do
          requested_url_line(Logger.new(colorize: false)).should eq "Requested Url: /logger_spec"
        end
      end

      it "logs colored text when colorize is true" do
        with_global_colorize(true) do
          requested_url_line(Logger.new(colorize: true)).should eq "Requested Url: \e[35m/logger_spec\e[39m"
        end
      end

      context "at the boundary: control characters in the request values it logs" do
        it "escapes a param value that would forge a log line" do
          lines = logged_lines(HTTP::Request.new("GET", "/logger_spec?q=%0d%0aStatus:%20200%20Method:%20GET"))

          lines.should contain "q: \\r\\nStatus: 200 Method: GET"
          lines.each(&.should_not(match(/[\r\n\e]/)))
        end

        it "escapes a terminal escape sequence in a param value" do
          lines = logged_lines(HTTP::Request.new("GET", "/logger_spec?q=%1b%5b2J"))

          lines.should contain "q: \\e[2J"
        end

        it "escapes each control character at the start and at the end of a param value and a param name" do
          CONTROL_CHARACTERS.each do |char|
            encoded = URI.encode_www_form(char.to_s)
            escaped = visible_escape(char)
            lines = logged_lines(HTTP::Request.new("GET", "/logger_spec?#{encoded}k=#{encoded}v&k#{encoded}=v#{encoded}"))

            lines.should contain "#{escaped}k: #{escaped}v"
            lines.should contain "k#{escaped}: v#{escaped}"
          end
        end

        it "escapes a TAB in a header value, the one control a header value may hold" do
          lines = logged_lines(HTTP::Request.new("GET", "/logger_spec", HTTP::Headers{"X-Note" => "a\tb"}))

          lines.should contain %(X-Note: ["a\\tb"])
          lines.each(&.should_not(match(/\t/)))
        end

        it "escapes control characters in a session value the app stored" do
          lines = logged_lines(HTTP::Request.new("GET", "/logger_spec")) do |context|
            context.session["note"] = "first\r\nsecond\u0085"
          end

          lines.should contain "note: first\\r\\nsecond\\u0085"
        end
      end

      context "just past the boundary: printable request values" do
        it "logs printable request values unchanged" do
          lines = logged_lines(HTTP::Request.new("GET", "/logger_spec?q=caf%C3%A9%20%7E"))

          lines.should contain "q: caf\u00E9 ~"
          lines.should_not contain "q: caf\\u00E9 \\u007E"
          lines.should contain "Requested Url: /logger_spec?q=caf%C3%A9%20%7E"
        end
      end
    end
  end
end
