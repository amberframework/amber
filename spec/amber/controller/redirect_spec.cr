require "../../spec_helper"

module Amber::Controller::Helpers
  describe Redirector do
    describe "#redirect" do
      context "at the boundary: redirect status and location (RFC 9110 sections 10.2.2 and 15.4)" do
        it "accepts a one-character path at both status edges" do
          [300, 308].each do |status|
            controller = build_controller
            Redirector.new("/", status: status).redirect(controller)
            assert_expected_response?(controller, "/", status)
          end
          controller = build_controller
          Redirector.new("/").redirect(controller)
          assert_expected_response?(controller, "/", 302)
        end
      end

      context "just past the boundary: invalid redirect" do
        it "refuses the neighboring status codes" do
          [299, 309].each do |status|
            failure = expect_raises(ArgumentError) do
              Redirector.new("/", status: status)
            end
            failure.message.should eq "Redirect status must be in 300..308, got #{status}"
          end
        end

        it "refuses an empty location with the exact redirect error" do
          failure = expect_raises(Amber::Exceptions::Controller::Redirect) { Redirector.new("") }
          failure.message.should eq "Cannot redirect to this location: "
        end
      end

      it "keeps a long location intact and rejects an embedded line break" do
        controller = build_controller
        path = "/" + "a" * 4_096
        Redirector.new(path).redirect(controller)
        assert_expected_response?(controller, path, 302)
        failure = expect_raises(Amber::Exceptions::Controller::Redirect) do
          Redirector.new("/first\r\nsecond").redirect(build_controller)
        end
        failure.message.should eq "Cannot redirect to this location: /first\\r\\nsecond. Only a path on this host or a well-formed http or https URL is accepted, with or without allow_other_host: true."
      end

      it "redirects to location" do
        controller = build_controller
        redirector = Redirector.new("/some_path")
        redirector.redirect(controller)
        assert_expected_response?(controller, "/some_path", 302)
      end

      it "raises Exception::Controller::Redirect on invalid location" do
        controller = build_controller
        expect_raises Exceptions::Controller::Redirect, /\ACannot redirect to this location: \z/ do
          redirector = Redirector.new("", params: {"user_id" => "123"})
          redirector.redirect(controller)
        end
      end

      context "with params" do
        it "redirect to location and adds params to url" do
          controller = build_controller
          redirector = Redirector.new("/some_path", params: {"user_id" => "123"})
          redirector.redirect(controller)
          assert_expected_response?(controller, "/some_path?user_id=123", 302)
          controller.response.headers["location"] = ""
        end

        it "joins params to a location that has a query with '&'" do
          controller = build_controller
          redirector = Redirector.new("/search?q=1", params: {"page" => "2"})
          redirector.redirect(controller)
          assert_expected_response?(controller, "/search?q=1&page=2", 302)
        end

        it "adds params to a location that ends in '?' without another separator" do
          controller = build_controller
          redirector = Redirector.new("/search?", params: {"page" => "2"})
          redirector.redirect(controller)
          assert_expected_response?(controller, "/search?page=2", 302)
        end

        it "adds params before the location's fragment" do
          controller = build_controller
          redirector = Redirector.new("/search?q=1#results", params: {"page" => "2"})
          redirector.redirect(controller)
          assert_expected_response?(controller, "/search?q=1&page=2#results", 302)
        end

        it "adds params with '?' before a fragment when the location has no query" do
          controller = build_controller
          redirector = Redirector.new("/search#results", params: {"page" => "2"})
          redirector.redirect(controller)
          assert_expected_response?(controller, "/search?page=2#results", 302)
        end
      end

      context "with flash" do
        it "redirects to location and adds flash" do
          controller = build_controller
          redirector = Redirector.new("/some_path", flash: {"success" => "Record saved!"})
          redirector.redirect(controller)
          controller.flash["success"].should eq "Record saved!"
          assert_expected_response?(controller, "/some_path", 302)
        end
      end

      context "with a different status code" do
        it "redirects to location and sets a status code" do
          controller = build_controller
          redirector = Redirector.new("/some_path", status: 301)
          redirector.redirect(controller)
          assert_expected_response?(controller, "/some_path", 301)
        end
      end
    end

    describe ".from_controller_action" do
      Spec.before_suite do
        Amber::Server.router.draw :web do
          get "/redirect/:id", RedirectController, :show
          get "/redirect/:id/edit", RedirectController, :edit
          get "/redirect", RedirectController, :index
        end
      end

      it "raises an error for invalid controller/action" do
        expect_raises KeyError, %(Missing hash key: "badcontroller#bad") do
          Redirector.from_controller_action(:bad, :bad)
        end
      end

      it "redirects to full controller name as symbol" do
        # tmp fix for current travis crystal version.
        Amber::Server.router.draw :web do
          get "/redirect/:id", RedirectController, :show
          get "/redirect/:id/edit", RedirectController, :edit
          get "/redirect", RedirectController, :index
        end
        controller = build_controller
        redirector = Redirector.from_controller_action(:redirect, :show, params: {"id" => "5"})
        redirector.redirect(controller)
        assert_expected_response?(controller, "/redirect/5", 302)
      end

      it "redirects to full controller name as string" do
        controller = build_controller
        redirector = Redirector.from_controller_action("redirect", :show, params: {"id" => "5"})
        redirector.redirect(controller)
        assert_expected_response?(controller, "/redirect/5", 302)
      end

      it "redirects to full controller name as class" do
        controller = build_controller
        redirector = Redirector.from_controller_action(RedirectController, :show, params: {"id" => "5"})
        redirector.redirect(controller)
        assert_expected_response?(controller, "/redirect/5", 302)
      end

      it "redirects to :show" do
        controller = build_controller
        redirector = Redirector.from_controller_action(:redirect, :show, params: {"id" => "11"})
        redirector.redirect(controller)
        assert_expected_response?(controller, "/redirect/11", 302)
      end

      it "redirects to edit action" do
        controller = build_controller
        redirector = Redirector.from_controller_action(:redirect, :edit, params: {"id" => "123"})
        redirector.redirect(controller)
        assert_expected_response?(controller, "/redirect/123/edit", 302)
      end
    end

    describe "#redirect_back" do
      it "sets the correct response headers" do
        controller = build_controller("/redirect")
        controller.redirect_back
        controller.response.headers["Location"].should eq "/redirect"
      end

      it "raises an error" do
        controller = build_controller("")
        expect_raises Exceptions::Controller::Redirect, /\ACannot redirect to this location: \z/ do
          controller.redirect_back
        end
      end

      it "raises Exceptions::Controller::Redirect when the request has no Referer header" do
        request = HTTP::Request.new("GET", "/")
        controller = HelloController.new(create_context(request))
        expect_raises Exceptions::Controller::Redirect, /\ACannot redirect to this location: \z/ do
          controller.redirect_back
        end
      end
    end
  end
end
