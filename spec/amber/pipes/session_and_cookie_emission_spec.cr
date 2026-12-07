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
    %w(signed_cookie encrypted_cookie).each do |store|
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
  end
end
