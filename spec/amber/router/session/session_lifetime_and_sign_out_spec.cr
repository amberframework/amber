require "../../../spec_helper"

# Sessions expire after `session.max_age_seconds` (default two weeks) in
# every store, and sign-out ends a cookie session for every copy of its
# cookie.
private SECRET  = "l" * 64
private MAX_AGE = 3_600

# A session cookie value as Amber writes it for the cookie *name*.
private def bound_signed_session(name : String, session : Hash(String, String)) : String
  Amber::Support::MessageVerifier.new(SECRET).generate(session.to_json, purpose: name)
end

private def jar_holding(name : String, value : String) : Amber::Router::Cookies::Store
  jar = Amber::Router::Cookies::Store.new(nil, SECRET)
  jar.update({name => HTTP::Cookie.new(name, value)})
  jar
end

# Records every `expire` call, so a spec can see the time to live a session
# is given on the server.
class ExpiryRecordingSessionAdapter < Amber::Adapters::MemorySessionAdapter
  getter list_of_expiries = [] of Int32

  def expire(session_id : String, seconds : Int32) : Nil
    @list_of_expiries << seconds
    super
  end
end

describe "session lifetime and sign-out" do
  describe Amber::Router::Session::CookieStore do
    now = Time.utc
    revoked_sessions = Amber::Router::Session::RevokedSessionList.new("memory")

    context "at the boundary: a session exactly max_age_seconds old" do
      it "is read" do
        value = bound_signed_session("ses", {"user_id" => "42", "id" => "a", "_issued_at" => (now.to_unix - MAX_AGE).to_s})
        store = Amber::Router::Session::CookieStore.new(jar_holding("ses", value).signed, "ses", 0,
          max_age_seconds: MAX_AGE, revoked_sessions: revoked_sessions, now: now)

        store["user_id"].should eq("42")
        store.id_from_request.should eq("a")
      end
    end

    context "just past the boundary: a session max_age_seconds + 1 old" do
      it "is read as empty, and the empty session replaces the cookie" do
        value = bound_signed_session("ses", {"user_id" => "42", "id" => "a", "_issued_at" => (now.to_unix - MAX_AGE - 1).to_s})
        store = Amber::Router::Session::CookieStore.new(jar_holding("ses", value).signed, "ses", 0,
          max_age_seconds: MAX_AGE, revoked_sessions: revoked_sessions, now: now)

        store["user_id"].should be_nil
        store.id_from_request.should be_nil
        store.changed?.should be_true
      end
    end

    it "reads a session in the new form with no issue time as empty" do
      value = bound_signed_session("ses", {"user_id" => "42", "id" => "a"})
      store = Amber::Router::Session::CookieStore.new(jar_holding("ses", value).signed, "ses", 0,
        max_age_seconds: MAX_AGE, revoked_sessions: revoked_sessions, now: now)

      store["user_id"].should be_nil
    end

    it "reads a session written by 2.0.0-beta.21, gives it an issue time and rewrites it in the new form" do
      legacy_value = Amber::Support::MessageVerifier.new(SECRET).generate({"user_id" => "42", "id" => "b"}.to_json)
      jar = jar_holding("ses", legacy_value)
      store = Amber::Router::Session::CookieStore.new(jar.signed, "ses", 0,
        max_age_seconds: MAX_AGE, revoked_sessions: revoked_sessions, now: now)

      store["user_id"].should eq("42")
      store["_issued_at"].should eq(now.to_unix.to_s)
      store.changed?.should be_true
      store.set_session
      rewritten_value = jar_headers(jar).get("Set-Cookie").first.partition(';').first.partition('=').last
      Amber::Support::MessageVerifier.new(SECRET).verified(rewritten_value, purpose: "ses").should_not be_nil
    end

    it "starts a new lifetime at sign-in" do
      value = bound_signed_session("ses", {"user_id" => "42", "id" => "c", "_issued_at" => (now.to_unix - MAX_AGE).to_s})
      store = Amber::Router::Session::CookieStore.new(jar_holding("ses", value).signed, "ses", 0,
        max_age_seconds: MAX_AGE, revoked_sessions: revoked_sessions, now: now)

      store.regenerate_id
      store["_issued_at"].not_nil!.to_i64.should be >= now.to_unix
    end

    it "lists a destroyed session's id as revoked" do
      value = bound_signed_session("ses", {"user_id" => "42", "id" => "d", "_issued_at" => now.to_unix.to_s, "_signed_in" => "1"})
      store = Amber::Router::Session::CookieStore.new(jar_holding("ses", value).signed, "ses", 0,
        max_age_seconds: MAX_AGE, revoked_sessions: revoked_sessions, now: now)

      store.destroy
      revoked_sessions.revoked?("d", now.to_unix).should be_true
      revoked_sessions.revoked?("e", now.to_unix).should be_false
    end
  end

  describe Amber::Router::Session::AdapterSessionStore do
    now = Time.utc
    encryptor = Amber::Support::MessageEncryptor.new(SECRET)

    context "at the boundary: a session exactly max_age_seconds old" do
      it "is read" do
        adapter = Amber::Adapters::MemorySessionAdapter.new
        adapter.set("ses:a", "user_id", "42")
        value = Base64.strict_encode(encryptor.encrypt("#{now.to_unix - MAX_AGE}|ses:a", purpose: "ses"))
        store = Amber::Router::Session::AdapterSessionStore.new(adapter, jar_holding("ses", value), "ses", 0,
          max_age_seconds: MAX_AGE, now: now)

        store["user_id"].should eq("42")
        store.id_from_request.should eq("ses:a")
      end
    end

    context "just past the boundary: a session max_age_seconds + 1 old" do
      it "is deleted from the server and the visitor starts a new session" do
        adapter = Amber::Adapters::MemorySessionAdapter.new
        adapter.set("ses:b", "user_id", "42")
        value = Base64.strict_encode(encryptor.encrypt("#{now.to_unix - MAX_AGE - 1}|ses:b", purpose: "ses"))
        store = Amber::Router::Session::AdapterSessionStore.new(adapter, jar_holding("ses", value), "ses", 0,
          max_age_seconds: MAX_AGE, now: now)

        store["user_id"].should be_nil
        store.id_from_request.should be_nil
        adapter.empty?("ses:b").should be_true
      end
    end

    it "reads a cookie written by 2.0.0-beta.21 and marks the session to be rewritten" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      adapter.set("ses:c", "user_id", "42")
      legacy_value = Base64.strict_encode(encryptor.encrypt_and_sign("ses:c"))
      store = Amber::Router::Session::AdapterSessionStore.new(adapter, jar_holding("ses", legacy_value), "ses", 0,
        max_age_seconds: MAX_AGE, now: now)

      store["user_id"].should eq("42")
      store.issued_at.should eq(now.to_unix)
      store.changed?.should be_true
    end

    it "never keeps a session on the server past the end of its lifetime" do
      adapter = ExpiryRecordingSessionAdapter.new
      value = Base64.strict_encode(encryptor.encrypt("#{Time.utc.to_unix - MAX_AGE + 100}|ses:d", purpose: "ses"))
      store = Amber::Router::Session::AdapterSessionStore.new(adapter, jar_holding("ses", value), "ses", 1_209_600,
        max_age_seconds: MAX_AGE)

      store.touch
      adapter.list_of_expiries.last.should be <= 100
    end
  end
end

private def jar_headers(jar : Amber::Router::Cookies::Store) : HTTP::Headers
  headers = HTTP::Headers.new
  jar.write(headers)
  headers
end
