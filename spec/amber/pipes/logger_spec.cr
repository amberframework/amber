require "log/spec"
require "../../spec_helper"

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

  # The escape `Logger.escape_control_characters` writes for *char*.
  private def self.visible_escape(char : Char) : String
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
          before = GC.stats.total_bytes
          100.times { pipe.call(context) }
          (GC.stats.total_bytes - before).should eq 0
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
          lines.each { |line| line.should_not match /[\r\n\e]/ }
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

        it "escapes control characters in the requested URL and the method" do
          lines = logged_lines(HTTP::Request.new("G\eET", "/logger_spec\r\nStatus: 200"))

          lines.should contain "Requested Url: /logger_spec\\r\\nStatus: 200"
          lines.any?(&.includes?(" Method: G\\eET ")).should be_true
          lines.each { |line| line.should_not match /[\r\n\e]/ }
        end

        it "escapes control characters in a cookie value" do
          lines = logged_lines(HTTP::Request.new("GET", "/logger_spec", HTTP::Headers{"Cookie" => "flavor=oat\eend"}))

          lines.any? { |line| line.starts_with?("flavor: ") && line.includes?("oat\\eend") }.should be_true
          lines.each { |line| line.should_not match /\e/ }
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

    describe ".escape_control_characters" do
      it "escapes each C0 control, DEL and each C1 control alone, at the start, in the middle and at the end" do
        CONTROL_CHARACTERS.size.should eq 65
        CONTROL_CHARACTERS.each do |char|
          escaped = visible_escape(char)
          Logger.escape_control_characters(char.to_s).should eq escaped
          Logger.escape_control_characters("#{char}ab").should eq "#{escaped}ab"
          Logger.escape_control_characters("a#{char}b").should eq "a#{escaped}b"
          Logger.escape_control_characters("ab#{char}").should eq "ab#{escaped}"
        end
      end

      it "names CR, LF, TAB and ESC and writes the others as four hex digits" do
        Logger.escape_control_characters("\r\n\t\e").should eq "\\r\\n\\t\\e"
        Logger.escape_control_characters("\u0000").should eq "\\u0000"
        Logger.escape_control_characters("\u007F").should eq "\\u007F"
        Logger.escape_control_characters("\u0085").should eq "\\u0085"
      end

      context "at the boundary: the first and last character of each control range" do
        it "escapes U+0000, U+001F, U+007F, U+0080 and U+009F" do
          Logger.escape_control_characters("\u0000\u001F\u007F\u0080\u009F").should eq "\\u0000\\u001F\\u007F\\u0080\\u009F"
        end
      end

      context "just past the boundary: one character outside each control range" do
        it "keeps U+0020, U+007E and U+00A0 next to the escaped edges" do
          # U+001F and U+0020, U+007E and U+007F, U+009F and U+00A0.
          Logger.escape_control_characters("\u001F \u007E\u007F\u009F\u00A0").should eq "\\u001F ~\\u007F\\u009F\u00A0"
          Logger.escape_control_characters(" ").should eq " "
          Logger.escape_control_characters(" ").should_not eq "\\u0020"
          Logger.escape_control_characters("~").should eq "~"
          Logger.escape_control_characters("~").should_not eq "\\u007E"
          Logger.escape_control_characters("\u00A0").should eq "\u00A0"
        end
      end

      it "writes each byte that is not valid UTF-8 as two hex digits" do
        # 0x85 and 0x9B alone are C1 controls in an 8-bit terminal.
        Logger.escape_control_characters(String.new(Bytes[0x61, 0x85, 0x9B, 0xFF, 0x62])).should eq "a\\x85\\x9B\\xFFb"
        Logger.escape_control_characters(String.new(Bytes[0x80])).should eq "\\x80"
      end

      it "returns printable text, an empty value and a backslash unchanged, without a copy" do
        ["", "page=2 & more", "caf\u00E9 \u{1F600}", "C:\\path\\n"].each do |printable|
          Logger.escape_control_characters(printable).should be(printable)
        end
      end
    end
  end
end
