require "../../spec_helper"

private OWN_PAGE = "http://ours.example/form?step=2"

private def controller_from(referer : String?) : HelloController
  request = HTTP::Request.new("GET", "/")
  request.headers["Host"] = "ours.example"
  request.headers["Referer"] = referer if referer
  HelloController.new(create_context(request))
end

private def expect_location(controller : HelloController, location : String, status : Int32 = 302) : Nil
  controller.response.headers["Location"].should eq location
  controller.response.status_code.should eq status
end

private def expect_refusal(controller : HelloController, message : String, &) : Nil
  failure = expect_raises(Amber::Exceptions::Controller::Redirect) { yield }
  failure.message.should eq "Cannot redirect to this location: #{message}"
  controller.response.headers.has_key?("Location").should be_false
end

describe Amber::Controller::Helpers::Redirect do
  describe "#redirect_back with fallback_location" do
    it "returns to a Referer on this host ahead of the fallback" do
      {OWN_PAGE, "https://ours.example/form", "/form"}.each do |referer|
        controller = controller_from(referer)
        controller.redirect_back(fallback_location: "/pets")
        expect_location(controller, referer)
      end
    end

    {
      nil,
      "",
      "https://evil.example/",
      "//evil.example",
      "http://ours.example:81/form",
      "http://ours.example.evil.example/",
      "javascript:alert(1)",
      "https:evil.example",
      "/\\evil.example",
      " #{OWN_PAGE}",
    }.each do |referer|
      it "uses the fallback for the Referer #{referer.inspect}" do
        controller = controller_from(referer)
        controller.redirect_back(fallback_location: "/pets")
        expect_location(controller, "/pets")
      end
    end

    # Tab is the one control character `HTTP::Headers` stores.
    it "uses the fallback for a Referer that holds a tab" do
      controller = controller_from("/\t/evil.example")
      controller.redirect_back(fallback_location: "/pets")
      expect_location(controller, "/pets")
    end

    it "gives the fallback the call's status, params and flash" do
      controller = controller_from("https://evil.example/")
      controller.redirect_back(fallback_location: "/pets", status: 303, params: {"page" => "2"}, flash: {"notice" => "saved"})
      expect_location(controller, "/pets?page=2", status: 303)
      controller.flash["notice"].should eq "saved"
    end

    it "accepts an absolute fallback on this host" do
      controller = controller_from(nil)
      controller.redirect_back(fallback_location: "http://ours.example/pets")
      expect_location(controller, "http://ours.example/pets")
    end

    it "refuses an unsafe fallback" do
      {
        {"//evil.example", ". #{Amber::Controller::Helpers::RedirectReach::OtherHost.advice}"},
        {"https://evil.example/", ". #{Amber::Controller::Helpers::RedirectReach::OtherHost.advice}"},
        {"javascript:alert(1)", ". #{Amber::Controller::Helpers::RedirectReach::Unusable.advice}"},
        {"", ""},
      }.each do |fallback, advice|
        controller = controller_from("https://partner.example/")
        expect_refusal(controller, "#{fallback}#{advice}") { controller.redirect_back(fallback_location: fallback) }
      end
    end

    it "leaves an unsafe fallback unread while the Referer is accepted" do
      controller = controller_from(OWN_PAGE)
      controller.redirect_back(fallback_location: "//evil.example")
      expect_location(controller, OWN_PAGE)
    end

    it "raises for a nil fallback as without the argument" do
      controller = controller_from("")
      expect_refusal(controller, "") { controller.redirect_back(fallback_location: nil) }
    end

    context "and allow_other_host: true" do
      it "returns to a Referer on another host" do
        controller = controller_from("https://partner.example/start")
        controller.redirect_back(fallback_location: "/pets", allow_other_host: true)
        expect_location(controller, "https://partner.example/start")
      end

      it "accepts a fallback on another host" do
        controller = controller_from("javascript:alert(1)")
        controller.redirect_back(fallback_location: "https://partner.example/", allow_other_host: true)
        expect_location(controller, "https://partner.example/")
      end

      it "refuses a fallback with another scheme" do
        controller = controller_from(nil)
        expect_refusal(controller, "javascript:alert(1). #{Amber::Controller::Helpers::RedirectReach::Unusable.advice}") do
          controller.redirect_back(fallback_location: "javascript:alert(1)", allow_other_host: true)
        end
      end
    end
  end
end
