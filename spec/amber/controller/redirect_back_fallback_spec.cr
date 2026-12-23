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
      "/\t/evil.example",
      " #{OWN_PAGE}",
    }.each do |referer|
      it "uses the fallback for the Referer #{referer.inspect}" do
        controller = controller_from(referer)
        controller.redirect_back(fallback_location: "/pets")
        expect_location(controller, "/pets")
      end
    end

    it "gives the fallback the call's status, params and flash" do
      controller = controller_from("https://evil.example/")
      controller.redirect_back(fallback_location: "/pets", status: 303, params: {"page" => "2"}, flash: {"notice" => "saved"})
      expect_location(controller, "/pets?page=2", status: 303)
      controller.flash["notice"].should eq "saved"
    end

    it "leaves an unsafe fallback unread while the Referer is accepted" do
      controller = controller_from(OWN_PAGE)
      controller.redirect_back(fallback_location: "//evil.example")
      expect_location(controller, OWN_PAGE)
    end

    context "at the boundary: a fallback on this host" do
      it "accepts one slash and an absolute URL" do
        {"/", "http://ours.example/pets"}.each do |fallback|
          controller = controller_from(nil)
          controller.redirect_back(fallback_location: fallback)
          expect_location(controller, fallback)
        end
      end
    end

    context "just past the boundary: a fallback it refuses" do
      it "refuses an unsafe fallback" do
        {
          {"//evil.example", ". #{Amber::Controller::Helpers::RedirectReach::OtherHost.advice}"},
          {"https://evil.example/", ". #{Amber::Controller::Helpers::RedirectReach::OtherHost.advice}"},
          {"javascript:alert(1)", ". #{Amber::Controller::Helpers::RedirectReach::Unusable.advice}"},
          {"", ""},
        }.each do |fallback, advice|
          controller = controller_from("https://partner.example/")
          failure = expect_raises(Amber::Exceptions::Controller::Redirect) { controller.redirect_back(fallback_location: fallback) }
          failure.message.should eq "Cannot redirect to this location: #{fallback}#{advice}"
          controller.response.headers.has_key?("Location").should be_false
        end
      end

      it "raises for a nil fallback as without the argument" do
        failure = expect_raises(Amber::Exceptions::Controller::Redirect) do
          controller_from("").redirect_back(fallback_location: nil)
        end
        failure.message.should eq "Cannot redirect to this location: "
      end
    end
  end

  describe "#redirect_back with fallback_location and allow_other_host: true" do
    it "returns to a Referer on another host" do
      controller = controller_from("https://partner.example/start")
      controller.redirect_back(fallback_location: "/pets", allow_other_host: true)
      expect_location(controller, "https://partner.example/start")
    end

    context "at the boundary: a fallback on another host" do
      it "accepts a fallback on another host" do
        controller = controller_from("javascript:alert(1)")
        controller.redirect_back(fallback_location: "https://partner.example/", allow_other_host: true)
        expect_location(controller, "https://partner.example/")
      end
    end

    context "just past the boundary: a fallback with another scheme" do
      it "refuses a fallback with another scheme" do
        failure = expect_raises(Amber::Exceptions::Controller::Redirect) do
          controller_from(nil).redirect_back(fallback_location: "javascript:alert(1)", allow_other_host: true)
        end
        failure.message.should eq "Cannot redirect to this location: javascript:alert(1). #{Amber::Controller::Helpers::RedirectReach::Unusable.advice}"
      end
    end
  end
end
