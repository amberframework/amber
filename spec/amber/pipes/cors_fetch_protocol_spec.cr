require "../../spec_helper"

# The CORS pipe against the Fetch standard's CORS protocol: every header a
# preflight names must be allowed, credentials go only to a listed origin,
# one pipe answers concurrent requests without mixing them, and a refusal
# keeps the response's other headers.

private APP_ORIGIN  = "https://app.example"
private EVIL_ORIGIN = "https://evil.example"

# An output whose `flush` runs a block, so a spec can run a second request
# through the same pipe at the moment the first one writes its response.
private class OutputThatRunsOnFlush < IO
  def initialize(&@on_flush : -> Nil)
  end

  def read(slice : Bytes) : Int32
    0
  end

  def write(slice : Bytes) : Nil
  end

  def flush : Nil
    @on_flush.call
  end
end

private def cors_for_app(**options) : Amber::Pipe::CORS
  cors = Amber::Pipe::CORS.new(**options)
  cors.next = ->(_context : HTTP::Server::Context) { }
  cors
end

private def preflight(origin : String, method : String = "POST", requested_headers : String? = "Content-Type") : HTTP::Request
  headers = HTTP::Headers{"Origin" => origin, "Access-Control-Request-Method" => method}
  headers["Access-Control-Request-Headers"] = requested_headers if requested_headers
  HTTP::Request.new("OPTIONS", "/api", headers)
end

private def context_for(request : HTTP::Request, output : IO = IO::Memory.new) : HTTP::Server::Context
  HTTP::Server::Context.new(request, HTTP::Server::Response.new(output))
end

private def allow_origin(context : HTTP::Server::Context) : String?
  context.response.headers["Access-Control-Allow-Origin"]?
end

module Amber::Pipe
  describe CORS do
    describe "the headers a preflight asks to send" do
      it "refuses a preflight that names a header outside the allowlist beside an allowed one" do
        cors = cors_for_app(origins: [APP_ORIGIN], headers: ["Content-Type"])
        context = context_for(preflight(APP_ORIGIN, requested_headers: "Content-Type, X-Secret-Admin"))

        cors.call(context)

        context.response.status_code.should eq 403
        allow_origin(context).should be_nil
        context.response.headers["Access-Control-Allow-Headers"]?.should be_nil
      end

      it "refuses when the header outside the allowlist comes first" do
        cors = cors_for_app(origins: [APP_ORIGIN], headers: ["Content-Type"])
        context = context_for(preflight(APP_ORIGIN, requested_headers: "X-Secret-Admin,Content-Type"))

        cors.call(context)

        context.response.status_code.should eq 403
      end

      it "accepts allowed headers written with whitespace around them and in any letter case" do
        cors = cors_for_app(origins: [APP_ORIGIN], headers: ["Content-Type", "Accept"])
        [" Content-Type", "content-type , ACCEPT", "Accept,\tContent-Type "].each do |requested_headers|
          context = context_for(preflight(APP_ORIGIN, requested_headers: requested_headers))

          cors.call(context)

          context.response.status_code.should eq 200
          allow_origin(context).should eq APP_ORIGIN
        end
      end

      context "at the boundary: empty list elements beside allowed names (RFC 9110 section 5.6.1)" do
        {"Content-Type,,", "Content-Type, , Accept", ",Content-Type", "Content-Type,", " ,\tAccept ,, Content-Type, "}.each do |requested_headers|
          it "accepts #{requested_headers.inspect} and echoes it" do
            cors = cors_for_app(origins: [APP_ORIGIN], headers: ["Content-Type", "Accept"])
            context = context_for(preflight(APP_ORIGIN, requested_headers: requested_headers))

            cors.call(context)

            context.response.status_code.should eq 200
            allow_origin(context).should eq APP_ORIGIN
            context.response.headers["Access-Control-Allow-Headers"].should eq requested_headers
          end
        end
      end

      context "just past the boundary: a list that names no header, or an element that is not a field name" do
        {",", " , ", ",,\t,", "Content-Type, X Token", "Content-Type, X@Token", "Content-Type, \"Accept\"", "Content-Type;x=1"}.each do |requested_headers|
          it "refuses #{requested_headers.inspect} with 403 and no CORS headers" do
            cors = cors_for_app(origins: [APP_ORIGIN], headers: ["Content-Type", "Accept", "X Token", "X@Token"])
            context = context_for(preflight(APP_ORIGIN, requested_headers: requested_headers))

            cors.call(context)

            context.response.status_code.should eq 403
            allow_origin(context).should be_nil
            context.response.headers["Access-Control-Allow-Headers"]?.should be_nil
          end
        end
      end
    end

    describe "credentials" do
      it "raises for any origin (\"*\") with credentials, at construction" do
        expect_raises(ArgumentError, "cannot allow credentials for any origin") do
          CORS.new(origins: ["*"], credentials: true)
        end
        expect_raises(ArgumentError, "cannot allow credentials for any origin") do
          CORS.new(credentials: true)
        end
        expect_raises(ArgumentError, "cannot allow credentials for any origin") do
          CORS.new(origins: CORS::OriginList{"*", APP_ORIGIN}, credentials: true)
        end
      end

      it "raises when a setter would make the pair" do
        cors = CORS.new(origins: [APP_ORIGIN], credentials: true)
        expect_raises(ArgumentError, %(Amber::Pipe::CORS cannot allow credentials for any origin ("*"): list the origins that may send credentials, for example origins: ["https://app.example"])) { cors.origins = ["*"] }

        open_cors = CORS.new
        expect_raises(ArgumentError, %(Amber::Pipe::CORS cannot allow credentials for any origin ("*"): list the origins that may send credentials, for example origins: ["https://app.example"])) { open_cors.credentials = true }
      end

      it "answers any origin with a literal * and no credentials header" do
        cors = cors_for_app
        context = context_for(HTTP::Request.new("GET", "/me", HTTP::Headers{"Origin" => EVIL_ORIGIN}))

        cors.call(context)

        allow_origin(context).should eq "*"
        context.response.headers["Access-Control-Allow-Credentials"]?.should be_nil
      end

      it "sends credentials only with the listed origin echoed, and Vary: Origin" do
        cors = cors_for_app(origins: [APP_ORIGIN], credentials: true)
        context = context_for(HTTP::Request.new("GET", "/me", HTTP::Headers{"Origin" => APP_ORIGIN}))

        cors.call(context)

        allow_origin(context).should eq APP_ORIGIN
        context.response.headers["Access-Control-Allow-Credentials"].should eq "true"
        context.response.headers["Vary"].should eq "Origin"
      end

      it "sends an unlisted origin neither header" do
        cors = cors_for_app(origins: [APP_ORIGIN], credentials: true)
        context = context_for(HTTP::Request.new("GET", "/me", HTTP::Headers{"Origin" => EVIL_ORIGIN}))

        cors.call(context)

        context.response.status_code.should eq 403
        allow_origin(context).should be_nil
        context.response.headers["Access-Control-Allow-Credentials"]?.should be_nil
      end
    end

    describe "Vary" do
      it "varies on Origin for a request with no Origin, when origins are listed" do
        cors = cors_for_app(origins: [APP_ORIGIN])
        context = context_for(HTTP::Request.new("GET", "/api"))

        cors.call(context)

        context.response.headers["Vary"].should eq "Origin"
        allow_origin(context).should be_nil
      end

      it "varies on Origin for a refused origin" do
        cors = cors_for_app(origins: [APP_ORIGIN])
        context = context_for(HTTP::Request.new("GET", "/api", HTTP::Headers{"Origin" => EVIL_ORIGIN}))

        cors.call(context)

        context.response.headers["Vary"].should eq "Origin"
      end

      it "keeps the Vary another pipe wrote" do
        cors = cors_for_app(origins: [APP_ORIGIN])
        context = context_for(HTTP::Request.new("GET", "/api", HTTP::Headers{"Origin" => APP_ORIGIN}))
        context.response.headers["Vary"] = "Accept-Encoding"

        cors.call(context)

        context.response.headers["Vary"].should eq "Accept-Encoding,Origin"
      end
    end

    describe "requests that overlap on one pipe" do
      it "answers a preflight with its own origin when another request runs while it is written" do
        cors = cors_for_app(origins: ["https://good.example"])
        evil_context = context_for(HTTP::Request.new("GET", "/api", HTTP::Headers{"Origin" => EVIL_ORIGIN}))
        output = OutputThatRunsOnFlush.new { cors.call(evil_context) }
        good_context = context_for(preflight("https://good.example"), output)

        cors.call(good_context)

        allow_origin(good_context).should eq "https://good.example"
        good_context.response.status_code.should eq 200
        evil_context.response.status_code.should eq 403
        allow_origin(evil_context).should be_nil
      end

      it "answers each of two requests with its own origin when the first waits in the next handler" do
        entered = Channel(Nil).new
        release = Channel(Nil).new
        cors = CORS.new(origins: ["https://one.example", "https://two.example"])
        cors.next = ->(context : HTTP::Server::Context) do
          if context.request.path == "/waits"
            entered.send(nil)
            release.receive
          end
          nil
        end
        first = context_for(HTTP::Request.new("GET", "/waits", HTTP::Headers{"Origin" => "https://one.example"}))
        second = context_for(HTTP::Request.new("GET", "/runs", HTTP::Headers{"Origin" => "https://two.example"}))
        done = Channel(Nil).new

        spawn do
          cors.call(first)
          done.send(nil)
        end
        entered.receive
        cors.call(second)
        release.send(nil)
        done.receive

        allow_origin(first).should eq "https://one.example"
        allow_origin(second).should eq "https://two.example"
      end
    end

    describe "a refusal" do
      it "keeps the headers the SecurityHeaders pipe wrote" do
        security_headers = SecurityHeaders.new
        security_headers.next = cors_for_app(origins: [APP_ORIGIN])

        response = create_request_and_return_io(security_headers, preflight(EVIL_ORIGIN))

        response.status_code.should eq 403
        response.headers["X-Content-Type-Options"].should eq "nosniff"
        response.headers["X-Frame-Options"].should eq "DENY"
        response.headers["Content-Type"].should eq "text/plain"
        response.body.should eq "403 Forbidden\n"
        response.headers["Access-Control-Allow-Origin"]?.should be_nil
      end

      it "keeps them when a preflight names a header outside the allowlist" do
        security_headers = SecurityHeaders.new
        security_headers.next = cors_for_app(origins: [APP_ORIGIN], headers: ["Content-Type"])

        response = create_request_and_return_io(security_headers, preflight(APP_ORIGIN, requested_headers: "X-Secret-Admin"))

        response.status_code.should eq 403
        response.headers["X-Frame-Options"].should eq "DENY"
        response.headers["Access-Control-Allow-Origin"]?.should be_nil
      end
    end

    describe "an OPTIONS request that is not a preflight" do
      it "runs the rest of the pipeline as an ordinary cross-origin request" do
        reached = false
        cors = CORS.new(origins: [APP_ORIGIN])
        cors.next = ->(_context : HTTP::Server::Context) { reached = true; nil }
        context = context_for(HTTP::Request.new("OPTIONS", "/api", HTTP::Headers{"Origin" => APP_ORIGIN}))

        cors.call(context)

        reached.should be_true
        allow_origin(context).should eq APP_ORIGIN
      end
    end

    describe "a Regex origin" do
      subdomains = /https:\/\/[a-z0-9-]+\.app\.example/
      unanchored = /app\.example/

      it "allows an origin the pattern matches from its first character to its last" do
        cors = cors_for_app(origins: [subdomains], credentials: true)
        context = context_for(HTTP::Request.new("GET", "/", HTTP::Headers{"Origin" => "https://eu.app.example"}))

        cors.call(context)

        allow_origin(context).should eq "https://eu.app.example"
        context.response.headers["Access-Control-Allow-Credentials"].should eq "true"
      end

      {
        "a look-alike that continues past the allowed host" => "https://eu.app.example.evil.net",
        "a look-alike with the allowed host after its own"  => "https://evil.net.eu.app.example.evil.net",
        "a look-alike that carries the origin in its path"  => "https://evil.net/https://eu.app.example",
        "a look-alike that carries the origin as user info" => "https://eu.app.example@evil.net",
        "another port on the allowed host"                  => "https://eu.app.example:8443",
        "the allowed host in capital letters"               => "https://EU.APP.EXAMPLE",
        "the allowed host with a trailing dot"              => "https://eu.app.example.",
        "another scheme on the allowed host"                => "http://eu.app.example",
      }.each do |description, look_alike|
        it "refuses #{description}, with no CORS header" do
          cors = cors_for_app(origins: [subdomains], credentials: true)
          context = context_for(HTTP::Request.new("GET", "/", HTTP::Headers{"Origin" => look_alike}))

          cors.call(context)

          context.response.status_code.should eq 403
          allow_origin(context).should be_nil
          context.response.headers["Access-Control-Allow-Credentials"]?.should be_nil
        end
      end

      {
        "a suffix look-alike"    => "https://app.example.evil.net",
        "a prefix look-alike"    => "https://evilapp.example",
        "an embedded look-alike" => "https://evil.net/?app.example",
      }.each do |description, look_alike|
        it "refuses #{description} of a pattern written without anchors" do
          cors = cors_for_app(origins: [unanchored])
          context = context_for(HTTP::Request.new("GET", "/", HTTP::Headers{"Origin" => look_alike}))

          cors.call(context)

          context.response.status_code.should eq 403
          allow_origin(context).should be_nil
        end
      end

      it "matches the whole origin for each side of an alternation" do
        cors = cors_for_app(origins: [/https:\/\/a\.example|https:\/\/b\.example/])
        allowed = context_for(HTTP::Request.new("GET", "/", HTTP::Headers{"Origin" => "https://b.example"}))
        refused = context_for(HTTP::Request.new("GET", "/", HTTP::Headers{"Origin" => "https://b.example.evil.net"}))

        cors.call(allowed)
        cors.call(refused)

        allow_origin(allowed).should eq "https://b.example"
        refused.response.status_code.should eq 403
      end

      it "keeps the pattern's options" do
        cors = cors_for_app(origins: [/https:\/\/APP\.example/i])
        context = context_for(HTTP::Request.new("GET", "/", HTTP::Headers{"Origin" => "https://app.example"}))

        cors.call(context)

        allow_origin(context).should eq "https://app.example"
      end
    end

    describe "a String origin" do
      {
        "a suffix look-alike" => "https://app.example.evil.net",
        "a prefix look-alike" => "https://evilapp.example",
        "another port"        => "https://app.example:8443",
        "capital letters"     => "https://APP.example",
        "a trailing dot"      => "https://app.example.",
      }.each do |description, look_alike|
        it "refuses #{description}" do
          cors = cors_for_app(origins: [APP_ORIGIN], credentials: true)
          context = context_for(HTTP::Request.new("GET", "/", HTTP::Headers{"Origin" => look_alike}))

          cors.call(context)

          context.response.status_code.should eq 403
          allow_origin(context).should be_nil
        end
      end
    end

    describe "a preflight that names no headers" do
      it "is accepted on its method, and answered without Access-Control-Allow-Headers" do
        cors = cors_for_app(origins: [APP_ORIGIN], methods: %w(DELETE), credentials: true)
        context = context_for(preflight(APP_ORIGIN, method: "DELETE", requested_headers: nil))

        cors.call(context)

        context.response.status_code.should eq 200
        allow_origin(context).should eq APP_ORIGIN
        context.response.headers["Access-Control-Allow-Methods"].should eq "DELETE"
        context.response.headers["Access-Control-Allow-Headers"]?.should be_nil
      end

      it "is refused when its method is outside the allowlist" do
        cors = cors_for_app(origins: [APP_ORIGIN], methods: %w(PUT))
        context = context_for(preflight(APP_ORIGIN, method: "DELETE", requested_headers: nil))

        cors.call(context)

        context.response.status_code.should eq 403
      end

      it "is refused when the header is present and empty" do
        cors = cors_for_app(origins: [APP_ORIGIN])
        context = context_for(preflight(APP_ORIGIN, requested_headers: ""))

        cors.call(context)

        context.response.status_code.should eq 403
      end
    end

    describe "the method a preflight names" do
      it "accepts GET, HEAD and POST without their being listed" do
        cors = cors_for_app(origins: [APP_ORIGIN], methods: %w(PUT))
        {"GET", "HEAD", "POST"}.each do |method|
          context = context_for(preflight(APP_ORIGIN, method: method))
          cors.call(context)
          context.response.status_code.should eq 200
        end
      end

      it "refuses a method written in another letter case" do
        cors = cors_for_app(origins: [APP_ORIGIN], methods: %w(PUT))
        context = context_for(preflight(APP_ORIGIN, method: "put"))

        cors.call(context)

        context.response.status_code.should eq 403
      end
    end

    describe "the origin of a request" do
      it "is read from Origin only: X-Origin neither allows nor refuses" do
        cors = cors_for_app(origins: [APP_ORIGIN], credentials: true)
        named_allowed = context_for(HTTP::Request.new("GET", "/", HTTP::Headers{"X-Origin" => APP_ORIGIN}))
        named_refused = context_for(HTTP::Request.new("GET", "/", HTTP::Headers{"X-Origin" => EVIL_ORIGIN}))

        cors.call(named_allowed)
        cors.call(named_refused)

        allow_origin(named_allowed).should be_nil
        named_refused.response.status_code.should eq 200
      end
    end

    describe "the origin \"null\"" do
      it "raises with credentials, at construction and from the setters" do
        expect_raises(ArgumentError, /"null"/) { CORS.new(origins: ["null"], credentials: true) }
        cors = CORS.new(origins: [APP_ORIGIN], credentials: true)
        expect_raises(ArgumentError, /"null"/) { cors.origins = [APP_ORIGIN, "null"] }
      end

      it "is refused by a pipe that does not list it" do
        cors = cors_for_app(origins: [APP_ORIGIN], credentials: true)
        context = context_for(HTTP::Request.new("GET", "/", HTTP::Headers{"Origin" => "null"}))

        cors.call(context)

        context.response.status_code.should eq 403
      end
    end

    describe ".new" do
      it "takes origins as an Array(String), by position and by name" do
        CORS.new(["https://app.example"]).origins.should eq CORS::OriginList{"https://app.example"}
        CORS.new(origins: ["https://app.example"]).origins.should eq CORS::OriginList{"https://app.example"}
      end

      it "takes an OriginList of strings and rules" do
        rule = CORS::OriginRule.new { |origin| origin.ends_with?(".app.example") }
        cors = cors_for_app(origins: CORS::OriginList{APP_ORIGIN, rule})
        context = context_for(HTTP::Request.new("GET", "/", HTTP::Headers{"Origin" => "https://eu.app.example"}))

        cors.call(context)

        allow_origin(context).should eq "https://eu.app.example"
      end
    end
  end
end

describe "Amber::Pipe::CORS with an origin rule" do
  it "echoes the origin the rule accepts, refuses its neighbor and passes on a request without one" do
    list_of_paths_reached = [] of String
    rule = Amber::Pipe::CORS::OriginRule.new { |origin| origin == APP_ORIGIN }
    cors = Amber::Pipe::CORS.new(origins: [rule])
    cors.next = ->(context : HTTP::Server::Context) { list_of_paths_reached << context.request.path; nil }
    accepted = context_for(HTTP::Request.new("GET", "/accepted", HTTP::Headers{"Origin" => APP_ORIGIN}))
    neighbor = context_for(HTTP::Request.new("GET", "/neighbor", HTTP::Headers{"Origin" => "#{APP_ORIGIN}:8443"}))
    without_origin = context_for(HTTP::Request.new("GET", "/without-origin"))

    {accepted, neighbor, without_origin}.each { |context| cors.call(context) }

    accepted.response.status_code.should eq 200
    allow_origin(accepted).should eq APP_ORIGIN
    neighbor.response.status_code.should eq 403
    neighbor.response.headers.map(&.first).select(&.starts_with?("Access-Control-")).should be_empty
    without_origin.response.status_code.should eq 200
    allow_origin(without_origin).should be_nil
    list_of_paths_reached.should eq ["/accepted", "/without-origin"]
  end
end

describe "Amber::Pipe::CORS after a setter refused credentials for an open origin" do
  {
    "*"    => "Amber::Pipe::CORS cannot allow credentials for any origin (\"*\"): list the origins that may send credentials, for example origins: [\"https://app.example\"]",
    "null" => "Amber::Pipe::CORS cannot allow credentials for the origin \"null\": any page can send it, so list the origins that may send credentials, for example origins: [\"https://app.example\"]",
  }.each do |open_origin, refusal|
    it "leaves credentials off while #{open_origin.inspect} is listed, and turns them on for a named origin" do
      cors = cors_for_app(origins: [open_origin])
      error = expect_raises(ArgumentError, refusal) { cors.credentials = true }
      error.message.should eq refusal
      cors.credentials.should be_false
      open_answer = context_for(HTTP::Request.new("GET", "/", HTTP::Headers{"Origin" => "null"}))
      cors.call(open_answer)
      allow_origin(open_answer).should eq open_origin
      open_answer.response.headers["Access-Control-Allow-Credentials"]?.should be_nil

      cors.origins = [APP_ORIGIN]
      cors.credentials = true
      named_answer = context_for(HTTP::Request.new("GET", "/", HTTP::Headers{"Origin" => APP_ORIGIN}))
      cors.call(named_answer)
      allow_origin(named_answer).should eq APP_ORIGIN
      named_answer.response.headers["Access-Control-Allow-Credentials"].should eq "true"
    end

    it "keeps the named origin when #{open_origin.inspect} is refused beside credentials" do
      cors = cors_for_app(origins: [APP_ORIGIN], credentials: true)
      error = expect_raises(ArgumentError, refusal) { cors.origins = [open_origin] }
      error.message.should eq refusal
      cors.origins.should eq Amber::Pipe::CORS::OriginList{APP_ORIGIN}
      cors.credentials.should be_true
      refused = context_for(HTTP::Request.new("GET", "/", HTTP::Headers{"Origin" => "null"}))
      cors.call(refused)
      refused.response.status_code.should eq 403
      allow_origin(refused).should be_nil
    end
  end
end

private def answer_of(cors : Amber::Pipe::CORS, origin : String) : {Int32, String?, String?}
  context = context_for(HTTP::Request.new("GET", "/", HTTP::Headers{"Origin" => origin}))
  cors.call(context)
  {context.response.status_code, allow_origin(context), context.response.headers["Access-Control-Allow-Credentials"]?}
end

# Counts the calls of the public reader, to show that a request makes none.
private class CORSThatCountsReads < Amber::Pipe::CORS
  getter number_of_reads : UInt32 = 0_u32

  def origins : Amber::Pipe::CORS::OriginList
    @number_of_reads += 1_u32
    super
  end
end

describe "Amber::Pipe::CORS and arrays of origins held by the app" do
  {"null", "*", EVIL_ORIGIN}.each do |added_origin|
    it "keeps its origins when #{added_origin.inspect} is added to the array `origins` returns" do
      cors = cors_for_app(origins: [APP_ORIGIN], credentials: true)

      cors.origins << added_origin

      cors.origins.should eq Amber::Pipe::CORS::OriginList{APP_ORIGIN}
      answer_of(cors, added_origin).should eq({403, nil, nil})
      answer_of(cors, APP_ORIGIN).should eq({200, APP_ORIGIN, "true"})
    end

    it "keeps its origins when #{added_origin.inspect} is added to the array `origins=` returns" do
      cors = cors_for_app(origins: [EVIL_ORIGIN + ":8443"], credentials: true)

      returned = (cors.origins = [APP_ORIGIN])
      returned.should eq Amber::Pipe::CORS::OriginList{APP_ORIGIN}
      returned << added_origin

      cors.origins.should eq Amber::Pipe::CORS::OriginList{APP_ORIGIN}
      answer_of(cors, added_origin).should eq({403, nil, nil})
    end

    it "keeps its origins when #{added_origin.inspect} is added to the array given to the constructor" do
      list_of_given_origins = Amber::Pipe::CORS::OriginList{APP_ORIGIN}
      cors = cors_for_app(origins: list_of_given_origins, credentials: true)

      list_of_given_origins << added_origin

      answer_of(cors, added_origin).should eq({403, nil, nil})
      answer_of(cors, APP_ORIGIN).should eq({200, APP_ORIGIN, "true"})
    end

    it "keeps its origins when #{added_origin.inspect} is added to the array given to `origins=`" do
      cors = cors_for_app(origins: [EVIL_ORIGIN + ":8443"], credentials: true)
      list_of_given_origins = Amber::Pipe::CORS::OriginList{APP_ORIGIN}
      cors.origins = list_of_given_origins

      list_of_given_origins << added_origin

      answer_of(cors, added_origin).should eq({403, nil, nil})
      answer_of(cors, APP_ORIGIN).should eq({200, APP_ORIGIN, "true"})
    end
  end

  it "keeps its origins when the array `origins` returns is emptied" do
    cors = cors_for_app(origins: [APP_ORIGIN])

    cors.origins.clear

    answer_of(cors, APP_ORIGIN).should eq({200, APP_ORIGIN, nil})
  end

  it "allows one more origin once `origins=` assigns the whole list with it" do
    cors = cors_for_app(origins: [APP_ORIGIN], credentials: true)
    answer_of(cors, EVIL_ORIGIN).should eq({403, nil, nil})

    cors.origins = cors.origins << EVIL_ORIGIN

    answer_of(cors, EVIL_ORIGIN).should eq({200, EVIL_ORIGIN, "true"})
    answer_of(cors, APP_ORIGIN).should eq({200, APP_ORIGIN, "true"})
  end

  it "answers a request and a preflight from its own list, without the copying reader" do
    cors = CORSThatCountsReads.new(origins: [APP_ORIGIN])
    cors.next = ->(_context : HTTP::Server::Context) { }

    answer_of(cors, APP_ORIGIN).should eq({200, APP_ORIGIN, nil})
    cors.call(context_for(preflight(APP_ORIGIN)))

    cors.number_of_reads.should eq 0_u32
  end
end

private DEFAULT_METHODS = ["POST", "PUT", "PATCH", "DELETE"]
private DEFAULT_HEADERS = ["Accept", "Content-Type"]

private def preflight_status(cors : Amber::Pipe::CORS, method : String = "POST", requested_headers : String? = nil) : Int32
  context = context_for(preflight(APP_ORIGIN, method, requested_headers))
  cors.call(context)
  context.response.status_code
end

private def exposed_by(cors : Amber::Pipe::CORS) : String?
  context = context_for(HTTP::Request.new("GET", "/", HTTP::Headers{"Origin" => APP_ORIGIN}))
  cors.call(context)
  context.response.headers["Access-Control-Expose-Headers"]?
end

# Counts the calls of the public list readers, to show that a preflight makes none.
private class CORSThatCountsListReads < Amber::Pipe::CORS
  getter number_of_reads : UInt32 = 0_u32

  def methods : Array(String)
    @number_of_reads += 1_u32
    super
  end

  def headers : Array(String)
    @number_of_reads += 1_u32
    super
  end
end

describe "Amber::Pipe::CORS and the arrays of methods and headers held by the app" do
  it "keeps the constant and every pipe when a method is added to the array `methods` returns" do
    cors = cors_for_app(origins: [APP_ORIGIN])
    other_cors = cors_for_app(origins: [APP_ORIGIN])

    cors.methods << "PROPFIND"

    Amber::Pipe::CORS::ALLOW_METHODS.should eq DEFAULT_METHODS
    cors.methods.should eq DEFAULT_METHODS
    {cors, other_cors, cors_for_app(origins: [APP_ORIGIN])}.each do |pipe|
      preflight_status(pipe, method: "PROPFIND").should eq 403
    end
  ensure
    Amber::Pipe::CORS::ALLOW_METHODS.delete("PROPFIND")
  end

  it "keeps the constant and every pipe when a header is added to the array `headers` returns" do
    cors = cors_for_app(origins: [APP_ORIGIN])
    other_cors = cors_for_app(origins: [APP_ORIGIN])

    cors.headers << "X-Token"

    Amber::Pipe::CORS::ALLOW_HEADERS.should eq DEFAULT_HEADERS
    cors.headers.should eq DEFAULT_HEADERS
    {cors, other_cors, cors_for_app(origins: [APP_ORIGIN])}.each do |pipe|
      preflight_status(pipe, requested_headers: "X-Token").should eq 403
    end
  ensure
    Amber::Pipe::CORS::ALLOW_HEADERS.delete("X-Token")
  end

  it "keeps its methods when one is added to the array `methods=` returns" do
    cors = cors_for_app(origins: [APP_ORIGIN])

    returned = (cors.methods = ["PUT"])
    returned.should eq ["PUT"]
    returned << "PROPFIND"

    preflight_status(cors, method: "PROPFIND").should eq 403
  end

  it "keeps its headers when one is added to the array `headers=` returns" do
    cors = cors_for_app(origins: [APP_ORIGIN])

    returned = (cors.headers = ["Accept"])
    returned.should eq ["Accept"]
    returned << "X-Token"

    preflight_status(cors, requested_headers: "X-Token").should eq 403
  end

  it "keeps its methods when the array given to the constructor changes" do
    list_of_given_methods = ["PUT"]
    cors = cors_for_app(origins: [APP_ORIGIN], methods: list_of_given_methods)

    list_of_given_methods << "PROPFIND"

    preflight_status(cors, method: "PROPFIND").should eq 403
    preflight_status(cors, method: "PUT").should eq 200
  end

  it "keeps its headers when the array given to the constructor changes" do
    list_of_given_headers = ["Accept"]
    cors = cors_for_app(origins: [APP_ORIGIN], headers: list_of_given_headers)

    list_of_given_headers << "X-Token"

    preflight_status(cors, requested_headers: "X-Token").should eq 403
    preflight_status(cors, requested_headers: "Accept").should eq 200
  end

  it "keeps its methods when the array given to `methods=` changes" do
    cors = cors_for_app(origins: [APP_ORIGIN])
    list_of_given_methods = ["PUT"]
    cors.methods = list_of_given_methods

    list_of_given_methods << "PROPFIND"

    preflight_status(cors, method: "PROPFIND").should eq 403
    preflight_status(cors, method: "PUT").should eq 200
  end

  it "keeps its headers when the array given to `headers=` changes" do
    cors = cors_for_app(origins: [APP_ORIGIN])
    list_of_given_headers = ["Accept"]
    cors.headers = list_of_given_headers

    list_of_given_headers << "X-Token"

    preflight_status(cors, requested_headers: "X-Token").should eq 403
    preflight_status(cors, requested_headers: "Accept").should eq 200
  end

  it "keeps its exposed headers when the array given to the constructor changes" do
    list_of_given_headers = ["X-Page"]
    cors = cors_for_app(origins: [APP_ORIGIN], expose_headers: list_of_given_headers)

    list_of_given_headers << "X-Secret"

    exposed_by(cors).should eq "X-Page"
  end

  it "allows one more method once `methods=` assigns the whole list with it" do
    cors = cors_for_app(origins: [APP_ORIGIN])
    preflight_status(cors, method: "PROPFIND").should eq 403

    cors.methods = cors.methods << "PROPFIND"

    preflight_status(cors, method: "PROPFIND").should eq 200
    preflight_status(cors, method: "DELETE").should eq 200
  end

  it "allows one more header once `headers=` assigns the whole list with it" do
    cors = cors_for_app(origins: [APP_ORIGIN])
    preflight_status(cors, requested_headers: "X-Token").should eq 403

    cors.headers = cors.headers << "X-Token"

    preflight_status(cors, requested_headers: "X-Token").should eq 200
    preflight_status(cors, requested_headers: "Accept").should eq 200
  end

  it "answers a preflight from its own lists, without the copying readers" do
    cors = CORSThatCountsListReads.new(origins: [APP_ORIGIN])
    cors.next = ->(_context : HTTP::Server::Context) { }

    preflight_status(cors, requested_headers: "Accept").should eq 200

    cors.number_of_reads.should eq 0_u32
  end

  it "still lets `Preflight.valid?` judge a preflight against a pipe's lists" do
    cors = cors_for_app(origins: [APP_ORIGIN], methods: ["PUT"], headers: ["Accept"])

    Amber::Pipe::Preflight.valid?(context_for(preflight(APP_ORIGIN, "PUT", "Accept")), cors).should be_true
    Amber::Pipe::Preflight.valid?(context_for(preflight(APP_ORIGIN, "PATCH", "Accept")), cors).should be_false
    Amber::Pipe::Preflight.valid?(context_for(preflight(APP_ORIGIN, "PUT", "X-Token")), cors).should be_false
  end
end
