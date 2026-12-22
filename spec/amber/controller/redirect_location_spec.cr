require "../../spec_helper"

private OUR_HOST = "ours.example"

# How the two refusals of a location that is not empty end.
private NEEDS_OPTION = ". It leaves this request's host and port, or steps down from https to http. " \
                       "Pass allow_other_host: true when that is intended."
private NEVER_ACCEPTED = ". Only a path on this host or a well-formed http or https URL is accepted, " \
                         "with or without allow_other_host: true."

# A controller answering a request with *host* in its `Host` header, or
# without the header for nil. A trusted proxy reported *scheme*.
private def controller_at(host : String?, scheme : String = "http", referer : String? = nil) : HelloController
  request = HTTP::Request.new("GET", "/account/settings")
  request.headers["Host"] = host if host
  request.headers["Referer"] = referer if referer
  request.headers["X-Forwarded-Proto"] = scheme
  request.remote_address = Socket::IPAddress.new("127.0.0.1", 8080)
  HelloController.new(create_context(request))
end

private def expect_location(controller : HelloController, location : String) : Nil
  controller.response.headers["Location"].should eq location
  controller.response.status_code.should eq 302
end

# Expects the block's redirect to raise with exactly *message* and to leave
# the response as it was.
private def expect_refusal(controller : HelloController, message : String, &) : Nil
  failure = expect_raises(Amber::Exceptions::Controller::Redirect) { yield }
  failure.message.should eq message
  controller.response.headers.has_key?("Location").should be_false
  controller.response.status_code.should eq 200
end

private def expect_redirect(location : String, host : String? = OUR_HOST, scheme : String = "http") : Nil
  controller = controller_at(host, scheme)
  controller.redirect_to(location)
  expect_location(controller, location)
end

# *shown* is the location as the message writes it, when it is escaped.
private def expect_refused(location : String, reason : String, host : String? = OUR_HOST, scheme : String = "http", shown : String = location) : Nil
  controller = controller_at(host, scheme)
  expect_refusal(controller, "Cannot redirect to this location: #{shown}#{reason}") do
    controller.redirect_to(location)
  end
end

private def draw_leading_parameter_route : Nil
  Amber::Server.router.draw :web do
    get "/:id/redirect_location", RedirectLocationSpecController, :show
  end
end

describe Amber::Controller::Helpers::Redirect do
  describe "#redirect_to with a location" do
    context "at the boundary: locations that stay on this host" do
      {
        "a one-character path"                  => "/",
        "a local path"                          => "/safe",
        "a path with // after its first letter" => "/a//evil.example",
        "a path with a backslash later in it"   => "/a\\evil.example",
        "a path with a colon in it"             => "/javascript:alert(1)",
        "a query that holds a full URL"         => "/login?next=https://other.example",
        "a fragment that holds a full URL"      => "/login#//other.example",
        "a path outside ASCII"                  => "/caf\u00e9/\u00a0",
        "a query alone"                         => "?page=2",
        "a query alone that holds a full URL"   => "?next=https://other.example",
        "a fragment alone"                      => "#top",
        "a relative path"                       => "edit",
        "a relative path to the parent"         => "../edit",
        "a dot segment before //"               => ".//evil.example",
        "a colon after the first segment"       => "./java:script",
      }.each do |description, location|
        it "accepts #{description}: #{location.inspect}" do
          expect_redirect(location)
        end

        it "accepts #{description} without a Host header" do
          expect_redirect(location, host: nil)
        end
      end

      {
        {"http://ours.example", "ours.example", "http"},
        {"http://ours.example/", "ours.example", "http"},
        {"http://ours.example?next=//evil.example", "ours.example", "http"},
        {"http://ours.example#@evil.example", "ours.example", "http"},
        {"http://ours.example/a\\b@evil.example", "ours.example", "http"},
        {"HTTP://OURS.EXAMPLE/safe", "ours.example", "http"},
        {"http://ours.example/safe", "OURS.example", "http"},
        {"http://ours.example:80/safe", "ours.example", "http"},
        {"http://ours.example/safe", "ours.example:80", "http"},
        {"https://ours.example:443/safe", "ours.example", "https"},
        {"https://ours.example/safe", "ours.example:443", "https"},
        {"http://ours.example:3000/safe", "ours.example:3000", "http"},
        {"http://[::1]/safe", "[::1]", "http"},
        {"http://[0:0:0:0:0:0:0:1]:3000/safe", "[::1]:3000", "http"},
        {"http://ours.example./safe", "ours.example.", "http"},
      }.each do |location, host, scheme|
        it "accepts #{location.inspect} on #{scheme} with Host #{host.inspect}" do
          expect_redirect(location, host: host, scheme: scheme)
        end
      end

      it "accepts the step up from http to https on the same host" do
        expect_redirect("https://ours.example/safe")
        expect_redirect("https://ours.example:443/safe")
        expect_redirect("https://ours.example:3000/safe", host: "ours.example:3000")
      end
    end

    context "just past the boundary: locations that lead to another host" do
      {
        "a protocol-relative URL"        => "//evil.example",
        "a protocol-relative URL to us"  => "//ours.example/safe",
        "another https host"             => "https://evil.example",
        "another http host"              => "http://evil.example/safe",
        "our name as userinfo"           => "https://ours.example@evil.example",
        "our name and port as userinfo"  => "https://ours.example:80@evil.example",
        "userinfo before our own name"   => "http://user@ours.example/safe",
        "another port"                   => "http://ours.example:81/safe",
        "the https port written on http" => "http://ours.example:443/safe",
        "the http port written on https" => "https://ours.example:80/safe",
        "an empty port"                  => "http://ours.example:/safe",
        "a port past the last one"       => "http://ours.example:65536/safe",
        "a host that starts with ours"   => "http://ours.example.evil.example",
        "a host that ends with ours"     => "http://evilours.example",
        "a parent of our host"           => "http://example/safe",
        "a subdomain of our host"        => "http://www.ours.example/safe",
        "a trailing dot"                 => "http://ours.example./safe",
        "a percent escape in the host"   => "http://ours%2Eexample/safe",
        "a letter outside ASCII"         => "http://our\u017f.example/safe",
        "an ideographic full stop"       => "http://ours.example\u3002evil.example",
        "another IPv6 host"              => "http://[::2]/safe",
        "text after an IPv6 host"        => "http://[::1].evil.example/safe",
        "an upper-case scheme"           => "HTTPS://EVIL.EXAMPLE",
      }.each do |description, location|
        it "refuses #{description}: #{location.inspect}" do
          expect_refused(location, NEEDS_OPTION)
        end
      end

      it "refuses another port than the request's own" do
        expect_refused("http://ours.example:3001/safe", NEEDS_OPTION, host: "ours.example:3000")
        expect_refused("http://ours.example/safe", NEEDS_OPTION, host: "ours.example:3000")
        expect_refused("http://[::1]:3001/safe", NEEDS_OPTION, host: "[::1]:3000")
      end

      it "refuses a host without the dot that ends the request's own" do
        expect_refused("http://ours.example/safe", NEEDS_OPTION, host: "ours.example.")
      end

      it "refuses the step down from https to http on the same host" do
        controller = controller_at(OUR_HOST, scheme: "https")
        failure = expect_raises(Amber::Exceptions::Controller::Redirect) { controller.redirect_to("http://ours.example/safe") }
        failure.message.should eq "Cannot redirect to this location: http://ours.example/safe#{NEEDS_OPTION}"
      end

      it "refuses every absolute URL without a Host header, or with one that names no host" do
        {nil, "", ":80", "ours.example, evil.example"}.each do |host|
          expect_refused("http://ours.example/safe", NEEDS_OPTION, host: host)
        end
      end
    end

    context "just past the boundary: locations no option allows" do
      {
        "/\\evil.example",
        "\\\\evil.example",
        "\\/evil.example",
        "\\safe",
        "https:\\\\evil.example",
        "http://ours.example\\@evil.example",
        "http://ours.example\\safe",
      }.each do |location|
        it "refuses the backslash form #{location.inspect}" do
          expect_refused(location, NEVER_ACCEPTED, shown: location.gsub("\\", "\\\\"))
        end
      end

      {
        "javascript:alert(1)",
        "JavaScript:alert(1)",
        "data:text/html,x",
        "mailto:someone@ours.example",
        "ftp://ours.example/safe",
        "httpx://ours.example/safe",
        "ours.example:80/safe",
        ":safe",
        "https:evil.example",
        "http:safe",
        "https:/evil.example",
        "https:///evil.example",
        "https://",
        "https://?next=/safe",
        "http:",
        "//",
        "///evil.example",
        " /safe",
        " //evil.example",
        "  https://evil.example",
        " javascript:alert(1)",
        "https:// evil.example",
      }.each do |location|
        it "refuses #{location.inspect}" do
          expect_refused(location, NEVER_ACCEPTED)
        end
      end

      {
        {"/\t/evil.example", "/\\t/evil.example"},
        {"/\n/evil.example", "/\\n/evil.example"},
        {"/\r/evil.example", "/\\r/evil.example"},
        {"/\0/evil.example", "/\\u0000/evil.example"},
        {"\t//evil.example", "\\t//evil.example"},
        {"\n/safe", "\\n/safe"},
        {"\r/safe", "\\r/safe"},
        {"\0/safe", "\\u0000/safe"},
        {"/safe\n", "/safe\\n"},
        {"java\nscript:alert(1)", "java\\nscript:alert(1)"},
        {"ht\ttps://evil.example", "ht\\ttps://evil.example"},
        {"http://ours.example/\r\nX-Test: injected", "http://ours.example/\\r\\nX-Test: injected"},
      }.each do |location, shown|
        it "refuses the control character in #{location.inspect}" do
          expect_refused(location, NEVER_ACCEPTED, shown: shown)
        end
      end

      it "refuses the first and last control characters and accepts their neighbors" do
        {'\u0001', '\u001f', '\u007f', '\u0080', '\u009f'}.each do |character|
          expect_refused("/a#{character}", NEVER_ACCEPTED, shown: "/a#{character}".inspect_unquoted)
        end
        {'\u0020', '\u007e', '\u00a0'}.each { |character| expect_redirect("/a#{character}b") }
      end

      it "refuses an empty location before it reads the request" do
        {OUR_HOST, nil}.each do |host|
          failure = expect_raises(Amber::Exceptions::Controller::Redirect) { controller_at(host).redirect_to("") }
          failure.message.should eq "Cannot redirect to this location: "
        end
      end
    end

    it "bounds the location its refusal quotes at 100 characters" do
      longest_quoted = "//" + "\u00e9" * 98
      expect_refused(longest_quoted, NEEDS_OPTION)
      expect_refused(longest_quoted + "z", NEEDS_OPTION, shown: longest_quoted + "...")
      expect_refused("//" + "z" * 100_000, NEEDS_OPTION, shown: "//" + "z" * 98 + "...")
    end

    it "leaves the flash alone when it refuses" do
      controller = controller_at(OUR_HOST)
      expect_raises(Amber::Exceptions::Controller::Redirect, "Cannot redirect to this location: //evil.example#{NEEDS_OPTION}") do
        controller.redirect_to("//evil.example", flash: {"notice" => "signed in"})
      end
      controller.flash["notice"]?.should be_nil
      controller.redirect_to("/safe", flash: {"notice" => "signed in"})
      controller.flash["notice"].should eq "signed in"
    end

    it "adds params to an absolute URL on this host" do
      controller = controller_at(OUR_HOST)
      controller.redirect_to("http://ours.example", params: {"next" => "//evil.example"})
      expect_location(controller, "http://ours.example?next=%2F%2Fevil.example")
    end
  end

  describe "#redirect_to behind a proxy" do
    it "compares with the scheme a trusted proxy reported and with Host, never X-Forwarded-Host" do
      controller = controller_at(OUR_HOST, scheme: "https")
      controller.request.headers["X-Forwarded-Host"] = "evil.example"
      expect_refusal(controller, "Cannot redirect to this location: https://evil.example/#{NEEDS_OPTION}") do
        controller.redirect_to("https://evil.example/")
      end
      controller.redirect_to("https://ours.example/safe")
      expect_location(controller, "https://ours.example/safe")
    end

    it "disregards the scheme an untrusted peer reported" do
      controller = controller_at(OUR_HOST, scheme: "https")
      controller.request.remote_address = Socket::IPAddress.new("192.0.2.1", 8080)
      controller.redirect_to("http://ours.example/safe")
      expect_location(controller, "http://ours.example/safe")
    end

    context "at the boundary: the public URL with and without its default port" do
      it "accepts the public https URL when the proxy ends TLS and reports no scheme" do
        {"https://app.example/x", "https://app.example:443/x"}.each do |location|
          controller = controller_at("app.example")
          controller.request.headers.delete("X-Forwarded-Proto")
          controller.redirect_to(location)
          expect_location(controller, location)
        end
      end
    end

    context "just past the boundary: another port, or a rewritten Host" do
      it "refuses the next port" do
        controller = controller_at("app.example")
        controller.request.headers.delete("X-Forwarded-Proto")
        failure = expect_raises(Amber::Exceptions::Controller::Redirect) { controller.redirect_to("https://app.example:444/x") }
        failure.message.should eq "Cannot redirect to this location: https://app.example:444/x#{NEEDS_OPTION}"
      end

      it "refuses the public URL when the proxy rewrites Host, and accepts its path" do
        expect_refused("https://app.example/x", NEEDS_OPTION, host: "app.internal:3000")
        expect_redirect("/x", host: "app.internal:3000")
      end
    end
  end

  describe "#redirect_to with a controller and action" do
    it "keeps ordinary route parameters, query parameters and flash as they are" do
      Amber::Server.router.draw :web do
        get "/redirect_location/:id/edit", RedirectLocationSpecController, :edit
      end
      controller = controller_at(OUR_HOST)
      controller.redirect_to(RedirectLocationSpecController, :edit, params: {"id" => "42", "tab" => "profile"}, flash: {"notice" => "saved"})
      expect_location(controller, "/redirect_location/42/edit?tab=profile")
      controller.flash["notice"].should eq "saved"
    end

    context "at the boundary: a route parameter right after the first slash" do
      it "accepts a parameter that holds a host name" do
        draw_leading_parameter_route
        controller = controller_at(OUR_HOST)
        controller.redirect_to(RedirectLocationSpecController, :show, params: {"id" => "evil.example"})
        expect_location(controller, "/evil.example/redirect_location")
      end
    end

    context "just past the boundary: a parameter that adds a second slash" do
      it "refuses a route parameter that turns the path into another host" do
        draw_leading_parameter_route
        controller = controller_at(OUR_HOST)
        failure = expect_raises(Amber::Exceptions::Controller::Redirect) do
          controller.redirect_to(RedirectLocationSpecController, :show, params: {"id" => "/evil.example"})
        end
        failure.message.should eq "Cannot redirect to this location: //evil.example/redirect_location#{NEEDS_OPTION}"
        controller.response.headers.has_key?("Location").should be_false
      end
    end
  end

  describe "#redirect_back" do
    it "returns to a Referer on this host" do
      controller = controller_at(OUR_HOST, referer: "http://ours.example/form?step=2")
      controller.redirect_back
      expect_location(controller, "http://ours.example/form?step=2")
    end

    context "at the boundary: a Referer that still counts as this host" do
      it "accepts a path with a byte that is not valid UTF-8 and sends it unchanged" do
        controller = controller_at(OUR_HOST, referer: "/\xFF")
        controller.redirect_back
        controller.response.headers["Location"].to_slice.should eq Bytes['/'.ord, 0xFF]
        controller.response.status_code.should eq 302
      end

      it "accepts a path, the default port and a step up to https" do
        {"/form", "http://ours.example:80/form", "https://ours.example/form"}.each do |referer|
          controller = controller_at(OUR_HOST, referer: referer)
          controller.redirect_back
          expect_location(controller, referer)
        end
      end
    end

    context "just past the boundary: a Referer it refuses" do
      it "refuses a host with a byte that is not valid UTF-8 and escapes it in the message" do
        controller = controller_at(OUR_HOST, referer: "//\xFF")
        failure = expect_raises(Amber::Exceptions::Controller::Redirect) { controller.redirect_back }
        failure.message.should eq "Cannot redirect to this location: //\\xFF#{NEEDS_OPTION}"
        controller.response.headers.has_key?("Location").should be_false
      end

      it "refuses a Referer from another host, port or scheme" do
        {
          {"https://evil.example/", NEEDS_OPTION},
          {"http://ours.example.evil.example/", NEEDS_OPTION},
          {"http://ours.example:81/form", NEEDS_OPTION},
          {"javascript:alert(1)", NEVER_ACCEPTED},
        }.each do |referer, reason|
          controller = controller_at(OUR_HOST, referer: referer)
          failure = expect_raises(Amber::Exceptions::Controller::Redirect) { controller.redirect_back }
          failure.message.should eq "Cannot redirect to this location: #{referer}#{reason}"
          controller.response.headers.has_key?("Location").should be_false
        end
      end

      it "refuses an empty or missing Referer as an empty location" do
        {"", nil}.each do |referer|
          controller = controller_at(OUR_HOST, referer: referer)
          expect_refusal(controller, "Cannot redirect to this location: ") { controller.redirect_back }
        end
      end

      it "gives one rescue the empty, missing and foreign Referer alike" do
        {"", nil, "https://evil.example/", "javascript:alert(1)"}.each do |referer|
          controller = controller_at(OUR_HOST, referer: referer)
          begin
            controller.redirect_back(flash: {"notice" => "saved"})
          rescue Amber::Exceptions::Controller::Redirect
            controller.redirect_to("/pets")
          end
          expect_location(controller, "/pets")
          controller.flash["notice"]?.should be_nil
        end
      end
    end
  end
end

class RedirectLocationSpecController < Amber::Controller::Base
  def show
  end

  def edit
  end
end
