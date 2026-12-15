require "../../../spec_helper"
include SessionHelper

# Sign-in (`HTTP::Server::Context#regenerate_session!`) drops the session's
# CSRF token in every session store, so a token handed out before sign-in is
# refused after it and the next request that asks for a token gets a fresh
# one. The end-to-end examples follow a planted-cookie sign-in: the attacker
# gets a session cookie and a token, the victim signs in holding that cookie,
# and a forged POST then carries the victim's new cookie with the attacker's
# token.

private STORES = ["signed_cookie", "encrypted_cookie", "adapter"]

# The outcome of one request: the status it would answer with (403 when the
# CSRF pipe refused it, 200 otherwise) and its context.
private record Served, status : UInt16, context : HTTP::Server::Context

# Sends one *method* request for *path* through the Session and CSRF pipes,
# with *action* as the controller. *cookies* is what the browser sends and
# *token*, when given, goes in the `X-CSRF-TOKEN` header. With
# *token_keeping_store* the session is a `TokenKeepingCookieStore` read from
# the signed cookie, as an app that brings its own store would set it.
private def serve(method : String, path : String, cookies : HTTP::Headers = HTTP::Headers.new,
                  token : String? = nil, token_keeping_store : Bool = false,
                  &action : HTTP::Server::Context -> Nil) : Served
  headers = cookies.dup
  headers[Amber::Pipe::CSRF::HEADER_KEY] = token if token
  context = create_context(HTTP::Request.new(method, path, headers))
  context.session = TokenKeepingCookieStore.new(context.cookies.signed, "spec.session", 1_209_600) if token_keeping_store
  session_pipe = Amber::Pipe::Session.new
  csrf_pipe = Amber::Pipe::CSRF.new
  session_pipe.next = csrf_pipe
  csrf_pipe.next = action
  begin
    session_pipe.call(context)
    Served.new(200_u16, context)
  rescue error : Amber::Exceptions::Forbidden
    error.message.should eq "CSRF check failed."
    Served.new(403_u16, context)
  end
end

# The cookies a browser holds after *served*: the ones the response set, or
# *before* when it set none.
private def cookies_after(served : Served, before : HTTP::Headers) : HTTP::Headers
  return before unless served.context.response.headers.has_key?("Set-Cookie")

  browser_headers_after(served.context.response.headers)
end

# Runs the block with *strategy* as the CSRF token strategy, then restores
# the previous one.
private def with_token_strategy(strategy : Amber::Pipe::CSRF::PersistentToken.class | Amber::Pipe::CSRF::RefreshableToken.class, &)
  previous = Amber::Pipe::CSRF.token_strategy
  Amber::Pipe::CSRF.token_strategy = strategy
  yield
ensure
  Amber::Pipe::CSRF.token_strategy = previous if previous
end

# A store defined outside Amber whose `regenerate_id` keeps the CSRF token,
# as the built-in stores did before this change.
private class TokenKeepingCookieStore < Amber::Router::Session::CookieStore
  def regenerate_id : String
    kept_token = session[Amber::Pipe::CSRF::CSRF_KEY]?
    new_id = super
    session[Amber::Pipe::CSRF::CSRF_KEY] = kept_token if kept_token
    new_id
  end
end

# Plays the planted-cookie sign-in with *sign_in_method* and *sign_in_path*
# as the sign-in request (`POST /login` carries the attacker's token, as a
# sign-in form does; `GET /auth/callback` is a sign-in the CSRF pipe does
# not check, such as an OAuth callback) and returns the forged POST, the
# victim's own POST with a token issued after sign-in, and the CSRF token
# the session held right after `regenerate_session!`.
private def play_planted_cookie_sign_in(sign_in_method : String, sign_in_path : String,
                                        token_keeping_store : Bool = false) : {Served, Served, String?}
  attacker_token = ""
  attacker = serve("GET", "/login", token_keeping_store: token_keeping_store) { |context| attacker_token = Amber::Pipe::CSRF.token(context) }
  attacker.status.should eq 200
  planted_cookie = cookies_after(attacker, HTTP::Headers.new)
  planted_cookie.has_key?("Cookie").should be_true

  sign_in_token = sign_in_method == "POST" ? attacker_token : nil
  token_after_sign_in = nil
  signed_in = serve(sign_in_method, sign_in_path, planted_cookie, sign_in_token, token_keeping_store) do |context|
    context.regenerate_session!
    token_after_sign_in = context.session[Amber::Pipe::CSRF::CSRF_KEY]?
    context.session["user_id"] = "victim-42"
  end
  signed_in.status.should eq 200
  victim_cookie = cookies_after(signed_in, planted_cookie)
  victim_cookie.should_not eq planted_cookie

  forged = serve("POST", "/transfer", victim_cookie, attacker_token, token_keeping_store) do |context|
    context.response.print "transferred user=#{context.session["user_id"]?}"
  end

  victim_token = ""
  form = serve("GET", "/transfer", victim_cookie, token_keeping_store: token_keeping_store) { |context| victim_token = Amber::Pipe::CSRF.token(context) }
  form.status.should eq 200
  own = serve("POST", "/transfer", cookies_after(form, victim_cookie), victim_token, token_keeping_store) do |context|
    context.session["user_id"]?.should eq "victim-42"
  end

  {forged, own, token_after_sign_in}
end

describe "sign-in rotates the CSRF token" do
  STORES.each do |store|
    context "with session.store #{store}" do
      it "refuses the pre-login token after a sign-in form POST, and accepts the victim's fresh token (PersistentToken)" do
        with_session_store(store) do
          with_token_strategy(Amber::Pipe::CSRF::PersistentToken) do
            forged, own, token_after_sign_in = play_planted_cookie_sign_in("POST", "/login")

            forged.status.should eq 403
            own.status.should eq 200
            token_after_sign_in.should be_nil
          end
        end
      end

      it "refuses the pre-login token after a sign-in the CSRF pipe does not check, and accepts the victim's fresh token (PersistentToken)" do
        with_session_store(store) do
          with_token_strategy(Amber::Pipe::CSRF::PersistentToken) do
            forged, own, token_after_sign_in = play_planted_cookie_sign_in("GET", "/auth/callback")

            forged.status.should eq 403
            own.status.should eq 200
            token_after_sign_in.should be_nil
          end
        end
      end

      it "refuses the pre-login token after a sign-in the CSRF pipe does not check, and accepts the victim's fresh token (RefreshableToken)" do
        with_session_store(store) do
          with_token_strategy(Amber::Pipe::CSRF::RefreshableToken) do
            forged, own, token_after_sign_in = play_planted_cookie_sign_in("GET", "/auth/callback")

            forged.status.should eq 403
            own.status.should eq 200
            token_after_sign_in.should be_nil
          end
        end
      end

      it "drops only the CSRF token at sign-in and keeps every other value, under a new id" do
        with_session_store(store) do
          serve("GET", "/login") do |context|
            session = context.session
            session[Amber::Pipe::CSRF::CSRF_KEY] = "pre-login-token"
            # Keys one character away from the token's key are other values.
            session["csrf.toke"] = "kept-shorter"
            session["csrf.tokens"] = "kept-longer"
            session["user_name"] = "victim"
            id_before = session.id

            new_id = context.regenerate_session!

            new_id.should_not eq id_before
            session.id.should_not eq id_before
            # The adapter store keys the session by the cookie name and its id.
            new_id.should eq(store == "adapter" ? "spec.session:#{session.id}" : session.id)
            session[Amber::Pipe::CSRF::CSRF_KEY]?.should be_nil
            session["csrf.toke"]?.should eq "kept-shorter"
            session["csrf.tokens"]?.should eq "kept-longer"
            session["user_name"]?.should eq "victim"
          end
        end
      end

      it "signs in a session that holds no CSRF token, with nothing dropped" do
        with_session_store(store) do
          serve("GET", "/login") do |context|
            context.session["user_name"] = "victim"

            context.regenerate_session!

            context.session[Amber::Pipe::CSRF::CSRF_KEY]?.should be_nil
            context.session["user_name"]?.should eq "victim"
          end
        end
      end
    end
  end

  describe "#regenerate_id" do
    it "gives the session a new id and keeps its other values, in every store" do
      STORES.each do |store|
        with_session_store(store) do
          serve("GET", "/login") do |context|
            context.session["user_name"] = "victim"
            id_before = context.session.id

            context.session.regenerate_id

            context.session.id.should_not eq id_before
            context.session["user_name"]?.should eq "victim"
          end
        end
      end
    end

    context "at the boundary: the exact CSRF token key" do
      it "drops csrf.token through the store's own regenerate_id, in every store" do
        STORES.each do |store|
          with_session_store(store) do
            serve("GET", "/login") do |context|
              context.session[Amber::Pipe::CSRF::CSRF_KEY] = "pre-login-token"

              context.session.regenerate_id

              context.session[Amber::Pipe::CSRF::CSRF_KEY]?.should be_nil
            end
          end
        end
      end
    end

    context "just past the boundary: keys one character away from the CSRF token key" do
      it "keeps csrf.toke and csrf.tokens through the store's own regenerate_id, in every store" do
        STORES.each do |store|
          with_session_store(store) do
            serve("GET", "/login") do |context|
              context.session["csrf.toke"] = "kept-shorter"
              context.session["csrf.tokens"] = "kept-longer"

              context.session.regenerate_id

              context.session["csrf.toke"]?.should_not be_nil
              context.session["csrf.tokens"]?.should_not be_nil
              context.session["csrf.toke"]?.should eq "kept-shorter"
              context.session["csrf.tokens"]?.should eq "kept-longer"
            end
          end
        end
      end
    end
  end

  it "drops the CSRF token at sign-in when the session store's regenerate_id keeps it" do
    with_session_store("signed_cookie") do
      serve("GET", "/login") do |context|
        store = TokenKeepingCookieStore.new(context.cookies.signed, "spec.session", 1_209_600)
        store[Amber::Pipe::CSRF::CSRF_KEY] = "pre-login-token"
        context.session = store

        context.regenerate_session!

        store[Amber::Pipe::CSRF::CSRF_KEY]?.should be_nil
      end
    end
  end

  it "refuses the pre-login token after sign-in when the session store's regenerate_id keeps it, and accepts the victim's fresh token" do
    with_session_store("signed_cookie") do
      with_token_strategy(Amber::Pipe::CSRF::PersistentToken) do
        forged, own, token_after_sign_in = play_planted_cookie_sign_in("POST", "/login", token_keeping_store: true)

        forged.status.should eq 403
        own.status.should eq 200
        token_after_sign_in.should be_nil
      end
    end
  end
end
