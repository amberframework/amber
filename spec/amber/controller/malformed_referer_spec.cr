require "../../spec_helper"
require "../../support/plain_log"
require "log/spec"

private alias Reach = Amber::Controller::Helpers::RedirectReach

class MalformedRefererSpecController < Amber::Controller::Base
  def back
    redirect_back
  end

  def back_with_fallback
    redirect_back(fallback_location: "/pets")
  end

  def back_with_refused_fallback
    redirect_back(fallback_location: "https://elsewhere.example/")
  end

  def follow
    redirect_to request.query_params["next"]
  end
end

# The answer of an application in production, through the `Error` pipe unless
# *has_error_pipe* is false.
private def answer(path : String, referer : String?, accept : String = "text/plain", environment : Symbol = :production, has_error_pipe : Bool = true) : HTTP::Client::Response
  Amber.env = environment
  Amber::Server.router.draw :web do
    get "/back", MalformedRefererSpecController, :back
    get "/back-with-fallback", MalformedRefererSpecController, :back_with_fallback
    get "/back-with-refused-fallback", MalformedRefererSpecController, :back_with_refused_fallback
    get "/follow", MalformedRefererSpecController, :follow
  end
  pipeline = Amber::Pipe::Pipeline.new
  pipeline.build(:web) { plug Amber::Pipe::Error.new if has_error_pipe }
  pipeline.prepare_pipelines
  headers = HTTP::Headers{"Host" => "ours.example", "Accept" => accept}
  headers["Referer"] = referer if referer
  PlainLog.request(pipeline, HTTP::Request.new("GET", path, headers))
ensure
  Amber.env = :test
end

# Values the client got wrong.
private LIST_OF_MALFORMED = {
  "a space at the start"              => " https://a.example/",
  "a space in the path"               => "https://a.example/a b",
  "a space in the host"               => "https://a b.example/",
  "a tab"                             => "https://a.example/\ta",
  "a byte outside ASCII"              => "https://a.example/\u00e9",
  "a byte that is not valid UTF-8"    => "//\xFF",
  "a fragment"                        => "https://a.example/#top",
  "a quotation mark"                  => "https://a.example/\"",
  "an angle bracket"                  => "https://a.example/<b>",
  "no host"                           => "https://",
  "no host before a path"             => "http:///pets",
  "no host before a port"             => "http://:80/",
  "no host after two slashes"         => "//",
  "one slash"                         => "https:/a.example",
  "no slash"                          => "https:a.example",
  "a backslash first"                 => "\\\\a.example/",
  "a slash and a backslash"           => "/\\a.example/",
  "an empty scheme"                   => "://a.example/",
  "a scheme that starts with a digit" => "1a:b",
  "a scheme with an underscore"       => "a_b:c",
  "a port with letters"               => "https://a.example:port/",
  "a port with a letter at the end"   => "https://a.example:80x/",
  "a port with letters, no scheme"    => "//a.example:x/",
  "two ports"                         => "https://a.example:80:80/",
  "a bracket that never closes"       => "https://[::1/",
  "a bracket inside the host"         => "https://a[b/",
  "a closing bracket alone"           => "https://a]/",
  "brackets around a name"            => "https://[a.example]/",
  "empty brackets"                    => "https://[]/",
  "text after the brackets"           => "https://[::1]a/",
  "a zone in the brackets"            => "https://[fe80::1%25en0]/",
  "a percent sign without digits"     => "https://a.example/%zz",
  "a percent sign with one digit"     => "https://a.example/%4",
  "a percent sign at the end"         => "https://a.example/%",
  "a percent sign before a letter"    => "https://a.example/%4g",
  "a brace in the host"               => "https://a{b/",
  "a later address without a version" => "https://[v.a]/",
  "a later address without a value"   => "https://[v1.]/",
  "a later address without a dot"     => "https://[v1]/",
  "a later address, version not hex"  => "https://[vg.a]/",
  "a later address with a percent"    => "https://[v1.a%25b]/",
  "a later address with a slash"      => "https://[v1.a/b]/",
}

# Values with user information, which RFC 9110 section 10.1.3 forbids. Their
# text can hold a password.
private LIST_WITH_USER_INFORMATION = {
  "no host after a user name"       => "http://user@/",
  "a user name and a password"      => "https://user:pw@a.example/",
  "a user name"                     => "https://user@a.example/",
  "an empty user name"              => "https://@a.example/",
  "a user name with another scheme" => "ftp://user@a.example/",
  "a user name, no scheme"          => "//user:pw@a.example/",
  "a user name before a bad port"   => "https://user:pw@a.example:x/",
}

# Values the standard allows, that lead somewhere `redirect_back` does not go.
private LIST_OF_WELL_FORMED = {
  "the shortest host"             => "https://a",
  "a relative one with a host"    => "//a",
  "a port and a path"             => "http://a.example:8080/a?b=c",
  "capitals"                      => "HTTPS://A.EXAMPLE/",
  "an IPv6 address"               => "http://[::1]:3000/",
  "an IPv6 address alone"         => "https://[2001:db8::1]",
  "an address of a later version" => "http://[v1.a]:3000/",
  "one with every kind of sign"   => "http://[V1F.a:b-._~!$&'()*+,;=]/",
  "an empty port"                 => "https://a.example:/",
  "a port of one digit"           => "https://a.example:0/",
  "a port past the largest"       => "https://a.example:65536/",
  "a percent escape"              => "https://a.example/%C3%a9",
  "a percent escape at the end"   => "https://a.example/%2F",
  "an @ after the host"           => "https://a.example/@user",
  "brackets in a query"           => "https://a.example/?ids[]=1",
  "an address without a host"     => "file:///a",
  "characters browsers leave raw" => "https://a.example/?q=a|b^c`{d}\\",
  "a page without a URL"          => "about:blank",
  "an Android app"                => "android-app://com.example.search/",
  "a scheme of one letter"        => "a:b",
  "another scheme"                => "javascript:alert(1)",
}

describe Reach do
  describe ".malformed_referer?" do
    context "at the boundary: what RFC 9110 section 10.1.3 allows" do
      LIST_OF_WELL_FORMED.each do |description, referer|
        it "accepts #{description}: #{referer.inspect}" do
          Reach.malformed_referer?(referer).should be_false
        end
      end

      it "accepts an empty value, a path and a URL of 8,000 characters" do
        {"", "/", "p", "?q", "https://a.example/".ljust(8_000, 'p')}.each do |referer|
          Reach.malformed_referer?(referer).should be_false
        end
      end

      it "accepts the first and the last visible character, ! and ~" do
        Reach.malformed_referer?("https://a.example/!~").should be_false
      end
    end

    context "just past the boundary: what it does not allow" do
      LIST_OF_MALFORMED.merge(LIST_WITH_USER_INFORMATION).each do |description, referer|
        it "refuses #{description}: #{referer.inspect}" do
          Reach.malformed_referer?(referer).should be_true
        end
      end

      it "refuses the character before ! and the one after ~" do
        Reach.malformed_referer?("https://a.example/\u0020").should be_true
        Reach.malformed_referer?("https://a.example/\u007f").should be_true
      end
    end
  end
end

describe Amber::Controller::Helpers::Redirect do
  describe "#redirect_back without a page to go to" do
    LIST_OF_MALFORMED.each do |description, referer|
      it "answers 400 for a Referer with #{description}: #{referer.inspect}" do
        response = answer("/back", referer)
        response.status_code.should eq 400
        response.headers["Location"]?.should be_nil
        response.body.should eq "The Referer header is not a well-formed URL: #{referer.inspect_unquoted}"
      end
    end

    LIST_WITH_USER_INFORMATION.each do |description, referer|
      it "answers 400 for a Referer with #{description} and gives the reason without the value: #{referer.inspect}" do
        ::Log.capture("*", :debug) do |logs|
          response = answer("/back", referer)
          response.status_code.should eq 400
          response.body.should eq "The Referer header holds user information, which a client may not send"
          logs.check(:warn, "Error 400 - GET /back")
        end
      end
    end

    it "never repeats a value with an @ that is no user information, such as a mistyped address" do
      {"https:user:pw@a.example", "https:/user:pw@a.example/", " https://user:pw@a.example/", "https://a.example\\:pw@b.example/"}.each do |referer|
        Reach.malformed_referer?(referer).should be_true
        response = answer("/back", referer)
        response.status_code.should eq 400
        response.body.should start_with("The Referer header ")
        response.body.should_not contain("pw")
      end
    end

    LIST_OF_WELL_FORMED.each do |description, referer|
      it "answers 500 for #{description}, which the client may send: #{referer.inspect}" do
        response = answer("/back", referer)
        response.status_code.should eq 500
        response.headers["Location"]?.should be_nil
        response.body.should start_with("The server could not answer this request.")
      end
    end

    it "follows a Referer on the application's own host, also with a fragment" do
      {"https://ours.example/a", "https://ours.example/a#top"}.each do |referer|
        response = answer("/back", referer)
        {response.status_code, response.headers["Location"]?}.should eq({302, referer})
      end
    end

    it "answers 500 for a missing and an empty Referer" do
      {nil, ""}.each { |referer| answer("/back", referer).status_code.should eq 500 }
    end

    it "answers 400 in every format, in development too, and without the Error pipe" do
      message = "The Referer header is not a well-formed URL: https://"
      json = answer("/back", "https://", "application/json")
      {json.status_code, json.body}.should eq({400, {"error": message}.to_json})
      html = answer("/back", "https://", "text/html")
      {html.status_code, html.body}.should eq({400, "<html><body><pre>#{message}</pre></body></html>"})
      development = answer("/back", "https://", "text/html", :development)
      development.status_code.should eq 400
      development.body.should contain(message)
      bare = answer("/back", "https://", has_error_pipe: false)
      {bare.status_code, bare.body}.should eq({400, message})
    end

    it "logs a warning for the client's fault and an error with the advice for the application's" do
      ::Log.capture("error", :debug) do |logs|
        answer("/back", "https://")
        logs.check(:warn, "Error 400 - GET /back")
        logs.empty
      end
      ::Log.capture("error", :debug) do |logs|
        answer("/back", "https://a.example/")
        logs.check(:error, /\AError 500 - GET \/back - Request ID: /)
        logs.entry.exception.should_not(be_nil).message.to_s.should contain("Pass allow_other_host: true")
      end
    end

    it "quotes 100 characters of a long Referer" do
      body = answer("/back", " " + "p" * 100).body
      body.should eq "The Referer header is not a well-formed URL:  #{"p" * 99}..."
      answer("/back", " " + "p" * 99).body.should eq "The Referer header is not a well-formed URL:  #{"p" * 99}"
    end
  end

  it "uses the fallback for a malformed Referer" do
    LIST_OF_MALFORMED.merge(LIST_WITH_USER_INFORMATION).each_value do |referer|
      response = answer("/back-with-fallback", referer)
      {response.status_code, response.headers["Location"]?}.should eq({302, "/pets"})
    end
  end

  it "answers 500 for a fallback of the application's that is refused, whatever the Referer" do
    {nil, "https://", "https://a.example/"}.each do |referer|
      answer("/back-with-refused-fallback", referer).status_code.should eq 500
    end
  end

  it "answers 500 for a refused redirect_to, whose location the application passed on" do
    answer("/follow?next=https%3A%2F%2F", nil).status_code.should eq 500
    answer("/follow?next=https%3A%2F%2Fa.example", nil).status_code.should eq 500
  end
end
