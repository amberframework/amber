require "../../spec_helper"

private alias Reach = Amber::Controller::Helpers::RedirectReach

private def request_at(host : String?) : HTTP::Request
  request = HTTP::Request.new("GET", "/")
  request.headers["Host"] = host if host
  request
end

# `redirect_location_spec.cr` holds the full table of accepted and refused
# locations, driven through `redirect_to`.
describe Amber::Controller::Helpers::RedirectReach do
  describe ".of" do
    it "tells this host, another host and an unusable location apart" do
      request = request_at("ours.example")
      Reach.of("/pets", request).should eq Reach::ThisHost
      Reach.of("https://evil.example/pets", request).should eq Reach::OtherHost
      Reach.of("javascript:alert(1)", request).should eq Reach::Unusable
    end

    it "allocates nothing for a local path" do
      request = request_at("ours.example")
      expect_allocation_under(1_u64, "redirect to a local path") do
        Reach.of("/users/42/edit?tab=profile#name", request)
      end
    end

    context "at the boundary: the shortest location of each kind" do
      it "reads one character as this host and a one-letter host as another" do
        request = request_at("ours.example")
        {"/", "?", "#", "a"}.each { |location| Reach.of(location, request).should eq Reach::ThisHost }
        {"//a", "http://a"}.each { |location| Reach.of(location, request).should eq Reach::OtherHost }
        Reach.of("http://a", request_at("a")).should eq Reach::ThisHost
      end
    end

    context "just past the boundary: locations one character short" do
      it "reads none of them as this host" do
        request = request_at("ours.example")
        {"", "//", "http://", "http:/a", ":", " ", "\\"}.each do |location|
          reach = Reach.of(location, request)
          reach.should eq Reach::Unusable
          reach.this_host?.should be_false
        end
        Reach.of("http://a", request_at(nil)).this_host?.should be_false
      end
    end
  end

  describe "#accepted?" do
    it "accepts this host without the option" do
      Reach::ThisHost.accepted?(false).should be_true
    end

    context "at the boundary: another host with the option" do
      it "accepts this host and another host" do
        Reach::ThisHost.accepted?(true).should be_true
        Reach::OtherHost.accepted?(true).should be_true
      end
    end

    context "just past the boundary: another host without the option, unusable with it" do
      it "accepts neither" do
        Reach::OtherHost.accepted?(false).should be_false
        Reach::Unusable.accepted?(true).should be_false
        Reach::Unusable.accepted?(false).should be_false
      end
    end
  end

  describe "#advice" do
    it "names the option for another host" do
      Reach::OtherHost.advice.should eq "It leaves this request's host and port, or steps down from https to http. " \
                                        "Pass allow_other_host: true when that is intended."
    end

    context "at the boundary: a location the option cannot help" do
      it "says so" do
        Reach::Unusable.advice.should eq "Only a path on this host or a well-formed http or https URL is accepted, " \
                                         "with or without allow_other_host: true."
      end
    end

    context "just past the boundary: a location that is never refused" do
      it "has none" do
        Reach::ThisHost.advice.should be_nil
      end
    end
  end
end
