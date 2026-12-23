require "../../../spec_helper"

private def link_back_from(referer : String?, scheme : String = "http", host : String? = "ours.example", **options) : String
  headers = HTTP::Headers.new
  headers["Host"] = host if host
  headers["Referer"] = referer if referer
  request = HTTP::Request.new("GET", "/", headers)
  request.headers["X-Forwarded-Proto"] = scheme
  request.remote_address = Socket::IPAddress.new("127.0.0.1", 8080)
  HelloController.new(create_context(request)).link_back(**options)
end

private NO_PAGE = %(<a href="#">Back</a>)

private LIST_OF_UNUSABLE_REFERERS = {
  "another scheme"                   => "javascript:alert(document.cookie)",
  "another scheme in capitals"       => "JavaScript:alert(1)",
  "a data URL"                       => "data:text/html,<script>alert(1)</script>",
  "a space before the scheme"        => " javascript:alert(1)",
  "a tab inside the scheme"          => "java\tscript:alert(1)",
  "a control character at the start" => "\u0085javascript:alert(1)",
  "a backslash that starts a host"   => "/\\evil.example/",
  "two backslashes"                  => "\\\\evil.example/",
  "https without slashes"            => "https:evil.example",
  "https with one slash"             => "https:/evil.example",
  "no host"                          => "https://",
  "no host after two slashes"        => "//",
  "a backslash in the host"          => "http://ours.example\\@evil.example/",
}

describe Amber::Controller::Helpers::URLHelpers do
  describe "#link_back" do
    it "links to a page on this host" do
      link_back_from("http://ours.example/pets?page=2").should eq %(<a href="http://ours.example/pets?page=2">Back</a>)
    end

    it "passes the text and the attributes on, and keeps the option out of the tag" do
      link_back_from("/pets", text: "Go <back>", class: "btn").should eq %(<a href="/pets" class="btn">Go &lt;back&gt;</a>)
      link_back_from("/pets", allow_other_host: true).should eq %(<a href="/pets">Back</a>)
      link_back_from("https://evil.example/", text: "Go", class: "btn").should eq %(<a href="#" class="btn">Go</a>)
    end

    it "escapes a page on this host" do
      link_back_from(%(/pets?a=1&b="><script>)).should eq %(<a href="/pets?a=1&amp;b=&quot;&gt;&lt;script&gt;">Back</a>)
    end

    it "links nowhere for a missing or an empty Referer" do
      link_back_from(nil).should eq NO_PAGE
      link_back_from("").should eq NO_PAGE
    end

    context "at the boundary: a Referer that still counts as this host" do
      it "links to the shortest path, the default port and a step up to https" do
        {"/", "p", "http://ours.example", "http://OURS.example:80/pets", "https://ours.example/pets"}.each do |referer|
          link_back_from(referer).should eq %(<a href="#{referer}">Back</a>)
        end
      end

      it "links to a path of 8,000 characters" do
        referer = "/" + "p" * 7_999
        link_back_from(referer).should eq %(<a href="#{referer}">Back</a>)
      end
    end

    context "just past the boundary: another host, port or scheme" do
      it "links nowhere" do
        {
          "https://evil.example/", "http://ours.example.evil.example/", "http://ours.example:81/", "//evil.example/",
          "http://ours.example@evil.example/",
        }.each do |referer|
          link_back_from(referer).should eq NO_PAGE
        end
      end

      it "links nowhere for the step down from https to http, or without a Host to compare" do
        link_back_from("http://ours.example/pets", scheme: "https").should eq NO_PAGE
        link_back_from("http://ours.example/pets", host: nil).should eq NO_PAGE
      end
    end

    context "with allow_other_host: true" do
      it "links to a page on another host" do
        {"https://partner.example/start", "https://p", "//partner.example/"}.each do |referer|
          link_back_from(referer, allow_other_host: true).should eq %(<a href="#{referer}">Back</a>)
        end
      end
    end

    LIST_OF_UNUSABLE_REFERERS.each do |description, referer|
      it "links nowhere for #{description}, with the option too: #{referer.inspect}" do
        link_back_from(referer).should eq NO_PAGE
        link_back_from(referer, allow_other_host: true).should eq NO_PAGE
      end
    end
  end
end
