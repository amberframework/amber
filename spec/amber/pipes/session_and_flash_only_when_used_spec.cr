require "../../spec_helper"
include SessionHelper
include AllocationHelper

# The Session, Flash and CSRF pipes in the order a generated app's `:web`
# pipeline plugs them, ending in *action*.
private def web_pipes_ending_in(&action : HTTP::Server::Context -> Nil) : Amber::Pipe::Session
  session_pipe = Amber::Pipe::Session.new
  flash_pipe = Amber::Pipe::Flash.new
  csrf_pipe = Amber::Pipe::CSRF.new
  session_pipe.next = flash_pipe
  flash_pipe.next = csrf_pipe
  csrf_pipe.next = action
  session_pipe
end

module Amber::Pipe
  describe "a :web request that never asks for its session or flash" do
    {"signed_cookie", "encrypted_cookie"}.each do |store|
      context "with store: #{store}" do
        it "builds no session, no flash and no cookie store when the request sent no Cookie header" do
          with_session_store(store) do
            context = create_context(HTTP::Request.new("GET", "/"))

            web_pipes_ending_in { |_context| }.call(context)

            context.loaded_session.should be_nil
            context.loaded_flash.should be_nil
            context.response.headers.has_key?("Set-Cookie").should be_false
          end
        end

        # Held at the level this change reached: before it, each such request
        # allocated a cookie store, a session, a flash and two JSON documents
        # in these three pipes.
        it "allocates under 16 bytes per request in the Session, Flash and CSRF pipes" do
          with_session_store(store) do
            request_count = 10_000
            pipes = web_pipes_ending_in { |_context| }
            2_000.times { pipes.call(create_context(HTTP::Request.new("GET", "/"))) }
            list_of_contexts = Array.new(request_count) { create_context(HTTP::Request.new("GET", "/")) }

            allocated = bytes_allocated_by do
              list_of_contexts.each { |context| pipes.call(context) }
            end

            (allocated / request_count).should be < 16
          end
        end

        it "still gives the action a session and a flash it can write" do
          with_session_store(store) do
            pipes = web_pipes_ending_in do |context|
              context.session["name"] = "david"
              context.flash[:notice] = "Saved"
            end
            first_context = create_context(HTTP::Request.new("GET", "/"))
            pipes.call(first_context)
            first_context.response.headers.has_key?("Set-Cookie").should be_true

            second_context = create_context(HTTP::Request.new("GET", "/", browser_headers_after(first_context.response.headers)))
            notice_shown = nil
            name_kept = nil
            web_pipes_ending_in do |context|
              notice_shown = context.flash[:notice]?
              name_kept = context.session["name"]
            end.call(second_context)

            notice_shown.should eq "Saved"
            name_kept.should eq "david"
          end
        end

        it "carries an unread flash on to the next request without rewriting the session" do
          with_session_store(store) do
            first_context = create_context(HTTP::Request.new("GET", "/"))
            web_pipes_ending_in { |context| context.flash[:notice] = "Saved" }.call(first_context)

            second_context = create_context(HTTP::Request.new("GET", "/", browser_headers_after(first_context.response.headers)))
            web_pipes_ending_in { |_context| }.call(second_context)

            second_context.response.headers.has_key?("Set-Cookie").should be_false
            second_context.session[Flash::PARAM_KEY]?.should eq %({"notice":"Saved"})
          end
        end

        it "clears a stored flash that holds no messages, as before" do
          with_session_store(store) do
            # Only the Session pipe serves the first request, so the empty
            # flash stays in the session it writes.
            first_context = create_context(HTTP::Request.new("GET", "/"))
            first_context.session[Flash::PARAM_KEY] = "{}"
            Session.new.call(first_context)

            second_context = create_context(HTTP::Request.new("GET", "/", browser_headers_after(first_context.response.headers)))
            web_pipes_ending_in { |_context| }.call(second_context)

            second_context.session.has_key?(Flash::PARAM_KEY).should be_false
            second_context.response.headers.has_key?("Set-Cookie").should be_true
          end
        end

        it "reads the session of a request that sent a Cookie header, as before" do
          with_session_store(store) do
            context = create_context(HTTP::Request.new("GET", "/", HTTP::Headers{"Cookie" => "theme=dark"}))

            web_pipes_ending_in { |_context| }.call(context)

            context.loaded_session.should_not be_nil
            context.response.headers.has_key?("Set-Cookie").should be_false
          end
        end
      end
    end

    it "still touches a server-side session on every request (store: adapter)" do
      with_session_store("adapter") do
        context = create_context(HTTP::Request.new("GET", "/"))

        web_pipes_ending_in { |_context| }.call(context)

        context.loaded_session.should be_a(Amber::Router::Session::AdapterSessionStore)
        context.response.headers.has_key?("Set-Cookie").should be_false
      end
    end
  end

  describe Amber::Router::Flash::FlashStore do
    it "reads an empty session form as an empty flash and writes it back unchanged" do
      flash = Amber::Router::Flash::FlashStore.from_session("{}")

      flash.empty?.should be_true
      flash.to_session.should eq "{}"
    end

    it "writes an empty flash as {} after its one message was read" do
      flash = Amber::Router::Flash::FlashStore.from_session(%({"notice":"Saved"}))
      flash["notice"]?.should eq "Saved"

      flash.to_session.should eq "{}"
    end
  end
end
