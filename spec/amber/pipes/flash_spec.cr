require "../../spec_helper"
require "json"
include SessionHelper

# Serves one request per step through the Session and Flash pipes, keeping
# the cookies each response sets the way a browser does, and returns the
# notice each step's action saw.
private def notices_across_requests(*list_of_steps : Amber::Router::Flash::FlashStore -> String?) : Array(String?)
  browser_cookies = HTTP::Cookies.new
  list_of_steps.map do |step|
    request_headers = HTTP::Headers.new
    browser_cookies.add_request_headers(request_headers)
    context = create_context(HTTP::Request.new("GET", "/", request_headers))
    notice_seen = nil
    serve_through_session_and_flash(context) { |action_context| notice_seen = step.call(action_context.flash) }
    HTTP::Cookies.from_server_headers(context.response.headers).each do |cookie|
      if cookie.expired?
        browser_cookies.delete(cookie.name)
      else
        browser_cookies << cookie
      end
    end
    notice_seen
  end.to_a
end

module Amber
  module Pipe
    describe Flash do
      # A flash with no messages must not create a session, whichever store
      # holds sessions.
      {"signed_cookie", "encrypted_cookie", "adapter"}.each do |store|
        context "with store: #{store}" do
          it "leaves no session when the flash is empty" do
            with_session_store(store) do
              sessions_before = shared_memory_session_adapter.size
              context = create_context(HTTP::Request.new("GET", "/"))

              serve_through_session_and_flash(context) { |_context| }

              context.response.headers.has_key?("Set-Cookie").should be_false
              shared_memory_session_adapter.size.should eq sessions_before
            end
          end

          it "carries a flash message to the next request, then clears it once read" do
            with_session_store(store) do
              first_context = create_context(HTTP::Request.new("POST", "/"))
              serve_through_session_and_flash(first_context) do |context|
                context.flash[:notice] = "Saved"
              end
              first_context.response.headers.has_key?("Set-Cookie").should be_true

              second_request = HTTP::Request.new("GET", "/", browser_headers_after(first_context.response.headers))
              second_context = create_context(second_request)
              notice_shown = nil
              serve_through_session_and_flash(second_context) do |context|
                notice_shown = context.flash[:notice]?
              end
              notice_shown.should eq "Saved"
              second_context.session.has_key?(Flash::PARAM_KEY).should be_false

              second_context.response.headers.has_key?("Set-Cookie").should be_true

              third_request = HTTP::Request.new("GET", "/", browser_headers_after(second_context.response.headers))
              third_context = create_context(third_request)
              notice_after_read = "unread"
              serve_through_session_and_flash(third_context) do |context|
                notice_after_read = context.flash[:notice]?
              end
              notice_after_read.should be_nil
            end
          end

          # Collar: a message read through `flash.notice` is shown once; the
          # request after the one that read it sees nothing.
          it "clears a message read through flash.notice on the next request" do
            with_session_store(store) do
              list_of_notices = notices_across_requests(
                ->(flash : Router::Flash::FlashStore) : String? { flash.notice = "Saved"; nil },
                ->(flash : Router::Flash::FlashStore) : String? { flash.notice },
                ->(flash : Router::Flash::FlashStore) : String? { flash.notice },
              )

              list_of_notices.should eq [nil, "Saved", nil]
            end
          end

          # Collar: `flash.keep` carries a read message exactly one more
          # request, and the request after that sees nothing.
          it "keeps a read message for exactly one more request with flash.keep" do
            with_session_store(store) do
              list_of_notices = notices_across_requests(
                ->(flash : Router::Flash::FlashStore) : String? { flash[:notice] = "Saved"; nil },
                ->(flash : Router::Flash::FlashStore) : String? { shown = flash[:notice]; flash.keep; shown },
                ->(flash : Router::Flash::FlashStore) : String? { flash[:notice] },
                ->(flash : Router::Flash::FlashStore) : String? { flash[:notice] },
              )

              list_of_notices.should eq [nil, "Saved", "Saved", nil]
            end
          end

          it "keeps a read message for exactly one more request with flash.keep(:notice)" do
            with_session_store(store) do
              list_of_notices = notices_across_requests(
                ->(flash : Router::Flash::FlashStore) : String? { flash[:notice] = "Saved"; nil },
                ->(flash : Router::Flash::FlashStore) : String? { shown = flash[:notice]; flash.keep(:notice); shown },
                ->(flash : Router::Flash::FlashStore) : String? { flash[:notice] },
                ->(flash : Router::Flash::FlashStore) : String? { flash[:notice] },
              )

              list_of_notices.should eq [nil, "Saved", "Saved", nil]
            end
          end

          # Collar: a message replaced after it was read is the one the next
          # request shows, once.
          it "carries a message written after the old one was read to the next request only" do
            with_session_store(store) do
              list_of_notices = notices_across_requests(
                ->(flash : Router::Flash::FlashStore) : String? { flash[:notice] = "Old"; nil },
                ->(flash : Router::Flash::FlashStore) : String? { shown = flash[:notice]; flash[:notice] = "New"; shown },
                ->(flash : Router::Flash::FlashStore) : String? { flash[:notice] },
                ->(flash : Router::Flash::FlashStore) : String? { flash[:notice] },
              )

              list_of_notices.should eq [nil, "Old", "New", nil]
            end
          end

          it "shows a flash.now(:notice, ...) message in its own request and never carries it" do
            with_session_store(store) do
              list_of_notices = notices_across_requests(
                ->(flash : Router::Flash::FlashStore) : String? { flash.now(:notice, "Hi"); flash[:notice] },
                ->(flash : Router::Flash::FlashStore) : String? { flash[:notice] },
              )

              list_of_notices.should eq ["Hi", nil]
            end
          end
        end
      end
    end
  end

  module Router
    describe Flash::FlashStore do
      describe ".from_session" do
        it "creates a flash store from json" do
          flashes = {"some_key" => "some_value"}
          json = flashes.to_json
          flash_store = Flash::FlashStore.from_session json

          flash_store.has_key?("some_key").should be_true
          flash_store["some_key"].should eq "some_value"
        end

        it "returns an empty flash store if json is invalid" do
          json = "some_key=some_value"
          flash_store = Flash::FlashStore.from_session json

          flash_store.has_key?("some_key").should be_false
        end
      end

      describe "#fetch" do
        it "returns the value" do
          flashes = {"some_key" => "some_value"}
          json = flashes.to_json
          flash_store = Flash::FlashStore.from_session json

          flash_store.fetch("some_key").should eq "some_value"
        end

        it "supports symbols" do
          flashes = {"some_key" => "some_value"}
          json = flashes.to_json
          flash_store = Flash::FlashStore.from_session json

          flash_store.fetch(:some_key).should eq "some_value"
        end

        it "returns the default value" do
          flashes = {"some_key" => "some_value"}
          json = flashes.to_json
          flash_store = Flash::FlashStore.from_session json

          flash_store.fetch(:some_other_key, "default").should eq "default"
        end

        it "marks the value as read" do
          flashes = {"some_key" => "some_value"}
          json = flashes.to_json
          flash_store = Flash::FlashStore.from_session json
          flash_store.fetch("some_key")
          flash_store = Flash::FlashStore.from_session flash_store.to_session

          flash_store.has_key?("some_key").should be_false
        end

        it "marks the value as read for default value implementation" do
          flashes = {"some_key" => "some_value"}
          json = flashes.to_json
          flash_store = Flash::FlashStore.from_session json
          flash_store.fetch("some_key", nil)
          flash_store = Flash::FlashStore.from_session flash_store.to_session

          flash_store.has_key?("some_key").should be_false
        end
      end

      describe "#each" do
        it "returns the list of key/value pairs" do
          flashes = {"some_key" => "some_value", "other_key" => "other_value"}
          json = flashes.to_json
          flash_store = Flash::FlashStore.from_session json
          test = Hash(String, String).new
          flash_store.each { |k, v| test[k] = v }
          test.size.should eq 2
        end

        it "marks the keys as read" do
          flashes = {"some_key" => "some_value", "other_key" => "other_value"}
          json = flashes.to_json
          flash_store = Flash::FlashStore.from_session json
          test = Hash(String, String).new
          flash_store.each { |k, v| test[k] = v }
          flash_store = Flash::FlashStore.from_session flash_store.to_session

          flash_store.has_key?("some_key").should be_false
        end
      end

      describe "#now" do
        it "does not keep key even if never read" do
          flash_store = Flash::FlashStore.new
          flash_store.now("some_key", "some_value")
          flash_store = Flash::FlashStore.from_session flash_store.to_session
          flash_store.has_key?("some_key").should be_false
        end
      end

      describe "#keep" do
        it "keeps the key after being read" do
          flashes = {"some_key" => "some_value"}
          json = flashes.to_json
          flash_store = Flash::FlashStore.from_session json
          flash_store.fetch("some_key")
          flash_store.keep("some_key")
          flash_store = Flash::FlashStore.from_session flash_store.to_session

          flash_store.has_key?("some_key").should be_true
        end
      end

      describe "#notice" do
        it "returns the message and marks it as read" do
          flash_store = Flash::FlashStore.from_session({"notice" => "Saved"}.to_json)

          flash_store.notice.should eq "Saved"
          flash_store.to_session.should eq "{}"
        end

        it "returns nil when no notice is set" do
          Flash::FlashStore.new.notice.should be_nil
        end

        it "is replaced by notice= after it was read" do
          flash_store = Flash::FlashStore.from_session({"notice" => "Old"}.to_json)
          flash_store.notice

          flash_store.notice = "New"

          flash_store.to_session.should eq %({"notice":"New"})
        end
      end

      describe "#alert" do
        it "returns the message and marks it as read" do
          flash_store = Flash::FlashStore.from_session({"alert" => "Failed"}.to_json)

          flash_store.alert.should eq "Failed"
          flash_store.to_session.should eq "{}"
        end

        it "returns nil when no alert is set" do
          Flash::FlashStore.new.alert.should be_nil
        end
      end

      describe "#[] with a String key" do
        it "marks the value as read" do
          flash_store = Flash::FlashStore.from_session({"notice" => "Saved"}.to_json)

          flash_store["notice"].should eq "Saved"
          flash_store.to_session.should eq "{}"
        end

        it "returns nil for a key that is not set" do
          Flash::FlashStore.new["missing"].should be_nil
        end
      end

      describe "#keep with no key" do
        it "keeps every read message for the next request" do
          flash_store = Flash::FlashStore.from_session({"notice" => "Saved", "alert" => "Check"}.to_json)
          flash_store[:notice]
          flash_store["alert"]

          flash_store.keep

          Hash(String, String).from_json(flash_store.to_session).should eq({"notice" => "Saved", "alert" => "Check"})
        end

        it "carries a flash.now message to the next request" do
          flash_store = Flash::FlashStore.new
          flash_store.now(:notice, "Hi")

          flash_store.keep

          flash_store.to_session.should eq %({"notice":"Hi"})
        end
      end

      describe "#keep with a Symbol key" do
        it "keeps that read message and lets the others go" do
          flash_store = Flash::FlashStore.from_session({"notice" => "Saved", "alert" => "Check"}.to_json)
          flash_store[:notice]
          flash_store[:alert]

          flash_store.keep(:notice)

          flash_store.to_session.should eq %({"notice":"Saved"})
        end
      end

      describe "#now with a Symbol key" do
        it "shows the message in this request and does not carry it" do
          flash_store = Flash::FlashStore.new

          flash_store.now(:notice, "Hi")

          flash_store[:notice]?.should eq "Hi"
          flash_store.to_session.should eq "{}"
        end
      end

      describe "writing a key after it was read" do
        it "carries the new value written with a Symbol key" do
          flash_store = Flash::FlashStore.from_session({"notice" => "Old"}.to_json)
          flash_store[:notice]

          flash_store[:notice] = "New"

          flash_store.to_session.should eq %({"notice":"New"})
        end

        it "carries the new value written with a String key" do
          flash_store = Flash::FlashStore.from_session({"notice" => "Old"}.to_json)
          flash_store["notice"]

          flash_store["notice"] = "New"

          flash_store.to_session.should eq %({"notice":"New"})
        end

        it "carries the new value merged in, as redirect_to's flash: option does" do
          flash_store = Flash::FlashStore.from_session({"notice" => "Old"}.to_json)
          flash_store[:notice]

          flash_store.merge!({"notice" => "New"})

          flash_store.to_session.should eq %({"notice":"New"})
        end

        it "carries a value written after a flash.now of the same key" do
          flash_store = Flash::FlashStore.new
          flash_store.now(:notice, "Now")

          flash_store[:notice] = "Next"

          flash_store.to_session.should eq %({"notice":"Next"})
        end
      end

      describe "<< Hash" do
        it "supports [] with String" do
          flashes = {"some_key" => "some_value"}
          json = flashes.to_json
          flash_store = Flash::FlashStore.from_session json

          flash_store["some_key"].should eq "some_value"
        end

        it "supports [] with Symbol" do
          flashes = {"some_key" => "some_value"}
          json = flashes.to_json
          flash_store = Flash::FlashStore.from_session json

          flash_store[:some_key].should eq "some_value"
        end

        it "supports []= with String" do
          flash_store = Flash::FlashStore.new
          flash_store["some_key"] = "some_value"

          flash_store["some_key"].should eq "some_value"
        end

        it "supports []= with Symbol" do
          flash_store = Flash::FlashStore.new
          flash_store[:some_key] = "some_value"

          flash_store[:some_key].should eq "some_value"
        end

        it "supports []= with Symbol but reading with String" do
          flash_store = Flash::FlashStore.new
          flash_store[:some_key] = "some_value"

          flash_store["some_key"].should eq "some_value"
        end

        it "supports []? with Symbol" do
          flashes = {"some_key" => "some_value"}
          json = flashes.to_json
          flash_store = Flash::FlashStore.from_session json

          flash_store[:some_other_key]?.should eq nil
          flash_store[:some_key]?.should eq "some_value"
        end

        it "supports []? with String" do
          flashes = {"some_key" => "some_value"}
          json = flashes.to_json
          flash_store = Flash::FlashStore.from_session json

          flash_store["some_other_key"]?.should eq nil
          flash_store["some_key"]?.should eq "some_value"
        end
      end
    end
  end
end
