require "../../spec_helper"

private def controller_with_referer(referer : String? = nil) : HelloController
  request = HTTP::Request.new("GET", "/")
  request.headers["Host"] = "ours.example"
  request.headers["Referer"] = referer if referer
  HelloController.new(create_context(request))
end

private def expect_location(controller : HelloController, location : String) : Nil
  controller.response.headers["Location"].should eq location
  controller.response.status_code.should eq 302
end

private def expect_never_accepted(controller : HelloController, shown : String, &) : Nil
  failure = expect_raises(Amber::Exceptions::Controller::Redirect) { yield }
  failure.message.should eq "Cannot redirect to this location: #{shown}. Only a path on this host or a well-formed " \
                            "http or https URL is accepted, with or without allow_other_host: true."
  controller.response.headers.has_key?("Location").should be_false
end

describe Amber::Controller::Helpers::Redirect do
  describe "#redirect_to with allow_other_host: true" do
    context "at the boundary: http and https URLs on any host" do
      {
        "/safe",
        "https://login.example/authorize?client_id=1",
        "http://login.example",
        "HTTPS://LOGIN.EXAMPLE:8443/",
        "https://user@login.example/",
        "https://b\u00fccher.example/",
        "https://[2001:db8::1]/",
        "https://l",
        "//login.example/authorize",
      }.each do |location|
        it "accepts #{location.inspect}" do
          controller = controller_with_referer
          controller.redirect_to(location, allow_other_host: true)
          expect_location(controller, location)
        end
      end

      it "accepts another host without a Host header" do
        controller = controller_with_referer
        controller.request.headers.delete("Host")
        controller.redirect_to("https://login.example/", allow_other_host: true)
        expect_location(controller, "https://login.example/")
      end

      it "applies to the path that route parameters produce" do
        Amber::Server.router.draw :web do
          get "/:id/redirect_other_host", RedirectOtherHostSpecController, :show
        end
        controller = controller_with_referer
        controller.redirect_to(RedirectOtherHostSpecController, :show, params: {"id" => "/login.example"}, allow_other_host: true)
        expect_location(controller, "//login.example/redirect_other_host")
      end

      it "keeps status, params and flash" do
        controller = controller_with_referer
        controller.redirect_to("https://login.example/?a=1", allow_other_host: true, status: 303, params: {"b" => "2"}, flash: {"notice" => "bye"})
        controller.response.headers["Location"].should eq "https://login.example/?a=1&b=2"
        controller.response.status_code.should eq 303
        controller.flash["notice"].should eq "bye"
      end
    end

    context "just past the boundary: other schemes, control characters and malformed URLs" do
      {
        {"javascript:alert(1)", "javascript:alert(1)"},
        {"data:text/html,x", "data:text/html,x"},
        {"ftp://login.example/", "ftp://login.example/"},
        {"java\nscript:alert(1)", "java\\nscript:alert(1)"},
        {"https://login.example/\r\nX-Test: 1", "https://login.example/\\r\\nX-Test: 1"},
        {"https://login.example/\0", "https://login.example/\\u0000"},
        {" https://login.example/", " https://login.example/"},
        {"https:login.example", "https:login.example"},
        {"https:/login.example", "https:/login.example"},
        {"https://", "https://"},
        {"https://evil.example\\@login.example/", "https://evil.example\\\\@login.example/"},
        {"/\\login.example", "/\\\\login.example"},
      }.each do |location, shown|
        it "refuses #{location.inspect}" do
          controller = controller_with_referer
          expect_never_accepted(controller, shown) { controller.redirect_to(location, allow_other_host: true) }
        end
      end

      it "refuses an empty location" do
        failure = expect_raises(Amber::Exceptions::Controller::Redirect) do
          controller_with_referer.redirect_to("", allow_other_host: true)
        end
        failure.message.should eq "Cannot redirect to this location: "
      end
    end

    it "refuses another host for allow_other_host: false" do
      controller = controller_with_referer
      failure = expect_raises(Amber::Exceptions::Controller::Redirect) do
        controller.redirect_to("https://login.example/", allow_other_host: false)
      end
      failure.message.should eq "Cannot redirect to this location: https://login.example/. It leaves this request's host and port, " \
                                "or steps down from https to http. Pass allow_other_host: true when that is intended."
    end
  end

  describe "#redirect_back with allow_other_host: true" do
    it "returns to a Referer on another host" do
      controller = controller_with_referer("https://partner.example/start")
      controller.redirect_back(allow_other_host: true)
      expect_location(controller, "https://partner.example/start")
    end

    context "at the boundary: the shortest host" do
      it "accepts a host of one letter" do
        controller = controller_with_referer("https://p")
        controller.redirect_back(allow_other_host: true)
        expect_location(controller, "https://p")
      end
    end

    context "just past the boundary: no host, or another scheme" do
      it "refuses both" do
        advice = "Only a path on this host or a well-formed http or https URL is accepted, with or without allow_other_host: true."
        { {"https://", "The Referer header is not a well-formed URL: https://"},
         {"javascript:alert(1)", "Cannot redirect to this location: javascript:alert(1). #{advice}"} }.each do |referer, message|
          failure = expect_raises(Amber::Exceptions::Controller::Redirect) { controller_with_referer(referer).redirect_back(allow_other_host: true) }
          failure.message.should eq message
        end
      end
    end
  end
end

class RedirectOtherHostSpecController < Amber::Controller::Base
  def show
  end
end
