require "../../spec_helper"
include SessionHelper

# A signed-in visitor's request context: the session cookie a first request
# received is sent back on this one.
private def signed_in_context(path : String = "/") : HTTP::Server::Context
  login = create_context(HTTP::Request.new("POST", "/login"))
  login.session[:user_id] = "42"
  Amber::Pipe::Session.new.call(login)
  create_context(HTTP::Request.new("POST", path, browser_headers_after(login.response.headers)))
end

private def list_of_set_cookies(context : HTTP::Server::Context) : Array(String)
  context.response.headers.get?("Set-Cookie") || [] of String
end

module Amber::Pipe
  describe Session do
    %w[signed_cookie encrypted_cookie adapter].each do |store|
      context "cookie attributes for #{store}" do
        it "sends HttpOnly and SameSite=Lax on plain HTTP in test" do
          with_session_store(store) do
            context = create_context(HTTP::Request.new("GET", "/"))
            context.session[:user_id] = "42"
            Session.new.call(context)
            cookie = list_of_set_cookies(context).first
            cookie.should start_with "spec.session="
            list_of_attributes = cookie.split(';').map(&.strip)
            list_of_attributes.should contain "HttpOnly"
            list_of_attributes.should contain "SameSite=Lax"
            list_of_attributes.should_not contain "Secure"
          end
        end

        it "sends Secure only over HTTPS and withholds the cookie on production HTTP" do
          Amber.env = :production
          with_session_store(store) do
            request = HTTP::Request.new("GET", "/", HTTP::Headers{"X-Forwarded-Proto" => "https"})
            request.remote_address = Socket::IPAddress.new("127.0.0.1", 54_321)
            secure = create_context(request)
            secure.session[:user_id] = "42"
            Session.new.call(secure)
            cookie = list_of_set_cookies(secure).first
            cookie.should start_with "spec.session="
            list_of_attributes = cookie.split(';').map(&.strip)
            list_of_attributes.should contain "Secure"
            list_of_attributes.should contain "HttpOnly"
            list_of_attributes.should contain "SameSite=Lax"

            # Both requests traverse the same trusted proxy. Its scheme
            # overrides TLS termination in the production settings fixture.
            plain_request = HTTP::Request.new("GET", "/", HTTP::Headers{"X-Forwarded-Proto" => "http"})
            plain_request.remote_address = Socket::IPAddress.new("127.0.0.1", 54_321)
            plain_request.https?.should be_false
            plain = create_context(plain_request)
            plain.session[:user_id] = "42"
            Session.new.call(plain)
            list_of_set_cookies(plain).should be_empty
          end
        ensure
          Amber.env = :test
        end
      end
    end

    %w[signed_cookie encrypted_cookie].each do |store|
      context "with the #{store} session store" do
        it "replaces the visitor's session cookie when the session is destroyed" do
          with_session_store(store) do
            logout = signed_in_context("/logout")
            logout.session[:user_id].should eq "42"
            logout.session.destroy
            Session.new.call(logout)

            list_of_set_cookies(logout).size.should eq 1
            after_logout = create_context(HTTP::Request.new("GET", "/", browser_headers_after(logout.response.headers)))
            after_logout.session[:user_id].should be_nil
            after_logout.session.as(Amber::Router::Session::CookieStore).session.empty?.should be_true
          end
        end

        it "replaces the cookie when the session is emptied through any Hash method" do
          with_session_store(store) do
            context = signed_in_context
            context.session.as(Amber::Router::Session::CookieStore).session.reject! { true }
            Session.new.call(context)

            list_of_set_cookies(context).size.should eq 1
            later = create_context(HTTP::Request.new("GET", "/", browser_headers_after(context.response.headers)))
            later.session[:user_id].should be_nil
          end
        end

        it "deletes a key assigned nil by Symbol and writes the cookie" do
          with_session_store(store) do
            context = signed_in_context
            context.session[:user_id] = nil
            context.session[:user_id].should be_nil
            Session.new.call(context)

            later = create_context(HTTP::Request.new("GET", "/", browser_headers_after(context.response.headers)))
            later.session[:user_id].should be_nil
          end
        end

        it "writes no cookie for a session that was only read" do
          with_session_store(store) do
            context = signed_in_context
            context.session[:user_id].should eq "42"
            Session.new.call(context)

            list_of_set_cookies(context).should be_empty
          end
        end
      end
    end

    context "with the adapter session store" do
      it "gives the visitor a new session id on destroy, and the cookie held before reads an empty session" do
        with_session_store("adapter") do
          login = create_context(HTTP::Request.new("POST", "/login"))
          login.session[:user_id] = "42"
          Session.new.call(login)
          headers_before_logout = browser_headers_after(login.response.headers)

          logout = create_context(HTTP::Request.new("POST", "/logout", headers_before_logout))
          logout.session[:user_id].should eq "42"
          id_before_logout = logout.session.as(Amber::Router::Session::AdapterSessionStore).session_id
          logout.session.destroy
          Session.new.call(logout)
          id_after_logout = logout.session.as(Amber::Router::Session::AdapterSessionStore).session_id
          headers_after_logout = browser_headers_after(logout.response.headers)

          id_after_logout.should_not eq id_before_logout
          list_of_set_cookies(logout).size.should eq 1
          headers_after_logout.should_not eq headers_before_logout

          # The visitor signs in again under the new id.
          next_login = create_context(HTTP::Request.new("POST", "/login", headers_after_logout))
          next_login.session.as(Amber::Router::Session::AdapterSessionStore).session_id.should eq id_after_logout
          next_login.session[:user_id] = "42"
          Session.new.call(next_login)

          # A copy of the cookie from before the logout reads nothing.
          replay = create_context(HTTP::Request.new("GET", "/", headers_before_logout))
          replay.session[:user_id].should be_nil
          replay.session.empty?.should be_true
        end
      end

      it "gives a new session id when the action regenerates the session before reading it" do
        with_session_store("adapter") do
          visit = create_context(HTTP::Request.new("GET", "/"))
          visit.session[:cart] = "3 items"
          Session.new.call(visit)
          headers_before_sign_in = browser_headers_after(visit.response.headers)

          sign_in = create_context(HTTP::Request.new("POST", "/login", headers_before_sign_in))
          sign_in.regenerate_session!
          Session.new.call(sign_in)
          headers_after_sign_in = browser_headers_after(sign_in.response.headers)

          headers_after_sign_in.should_not eq headers_before_sign_in
          create_context(HTTP::Request.new("GET", "/", headers_after_sign_in)).session[:cart].should eq "3 items"
          create_context(HTTP::Request.new("GET", "/", headers_before_sign_in)).session[:cart].should be_nil
        end
      end

      it "gives the visitor a new session id when the action regenerates the session at sign-in" do
        with_session_store("adapter") do
          visit = create_context(HTTP::Request.new("GET", "/"))
          visit.session[:cart] = "3 items"
          Session.new.call(visit)
          headers_before_sign_in = browser_headers_after(visit.response.headers)

          sign_in = create_context(HTTP::Request.new("POST", "/login", headers_before_sign_in))
          id_before_sign_in = sign_in.session.as(Amber::Router::Session::AdapterSessionStore).session_id
          sign_in.regenerate_session!
          sign_in.session[:user_id] = "42"
          Session.new.call(sign_in)
          headers_after_sign_in = browser_headers_after(sign_in.response.headers)

          sign_in.session.as(Amber::Router::Session::AdapterSessionStore).session_id.should_not eq id_before_sign_in

          signed_in = create_context(HTTP::Request.new("GET", "/", headers_after_sign_in))
          signed_in.session[:user_id].should eq "42"
          signed_in.session[:cart].should eq "3 items"

          replay = create_context(HTTP::Request.new("GET", "/", headers_before_sign_in))
          replay.session[:user_id].should be_nil
          replay.session[:cart].should be_nil
        end
      end
    end

    it "writes a cookie the action set when the session is untouched" do
      context = create_context(HTTP::Request.new("GET", "/"))
      context.cookies["theme"] = "dark"
      Session.new.call(context)

      list_of_set_cookies(context).map(&.partition(';').first).should eq ["theme=dark"]
    end

    it "writes a cookie the action set when the session was read and not changed" do
      context = signed_in_context
      context.session[:user_id].should eq "42"
      context.cookies["theme"] = "dark"
      Session.new.call(context)

      list_of_set_cookies(context).map(&.partition(';').first).should eq ["theme=dark"]
    end

    it "expires a cookie the action deleted when the session is untouched" do
      context = create_context(HTTP::Request.new("GET", "/", HTTP::Headers{"Cookie" => "theme=dark"}))
      context.cookies.delete("theme")
      Session.new.call(context)

      set_cookies = list_of_set_cookies(context)
      set_cookies.size.should eq 1
      set_cookies.first.should start_with "theme=;"
    end

    it "writes nothing for a request that touched neither cookies nor session" do
      context = create_context(HTTP::Request.new("GET", "/"))
      Session.new.call(context)

      context.response.headers.has_key?("Set-Cookie").should be_false
      context.loaded_cookies.should be_nil
    end
  end
end

module Amber::Router::Cookies
  describe Store do
    it "sends one Set-Cookie when a deleted cookie is set again through a signed, encrypted or permanent jar" do
      {"signed", "encrypted", "permanent"}.each do |kind|
        store = Store.build(HTTP::Request.new("GET", "/", HTTP::Headers{"Cookie" => "tok=old"}), "0123456789abcdef0123456789abcdef")
        store.delete("tok")
        if kind == "signed"
          store.signed["tok"] = "new"
        elsif kind == "encrypted"
          store.encrypted["tok"] = "new"
        else
          store.permanent["tok"] = "new"
        end
        headers = HTTP::Headers.new
        store.write(headers)

        headers.get("Set-Cookie").size.should eq 1
        headers.get("Set-Cookie").first.should_not start_with "tok=;"
      end
    end
    it "sends one expiring Set-Cookie when a cookie is set and then deleted" do
      store = Store.build(HTTP::Request.new("GET", "/", HTTP::Headers{"Cookie" => "tok=old"}), "agentc-placeholder:spec-signing-secret")
      store.set("tok", "new", expires: Time.utc + 1.hour)
      store.delete("tok")
      headers = HTTP::Headers.new
      store.write(headers)

      headers.get("Set-Cookie").size.should eq 1
      headers.get("Set-Cookie").first.should start_with "tok=;"
    end

    it "writes each waiting cookie once" do
      store = Store.build(HTTP::Request.new("GET", "/"), "agentc-placeholder:spec-signing-secret")
      store["theme"] = "dark"
      headers = HTTP::Headers.new
      store.write(headers)
      store.has_cookies_to_write?.should be_false
      store.write(headers)

      headers.get("Set-Cookie").size.should eq 1
    end
  end
end

private class CookieWithoutSessionPipeController < Amber::Controller::Base
  def show
    cookies["theme"] = "dark"
    "SHOWN"
  end
end

describe "a pipeline with no Session pipe" do
  it "still writes a cookie the action set" do
    Amber::Server.router.draw :cookie_without_session_pipe do
      get "/cookie_without_session_pipe", CookieWithoutSessionPipeController, :show
    end
    pipeline = Amber::Pipe::Pipeline.new
    pipeline.build :cookie_without_session_pipe do
      plug Amber::Pipe::PoweredByAmber.new
    end
    pipeline.prepare_pipelines
    context = create_context(HTTP::Request.new("GET", "/cookie_without_session_pipe"))

    pipeline.call(context)

    context.response.status_code.should eq 200
    list_of_set_cookies(context).map(&.partition(';').first).should eq ["theme=dark"]
  end
end
