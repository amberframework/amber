require "../../../spec_helper"

# A sign-out is never forgotten when the revoked session list fills up, an
# issue time ahead of the clock is refused, a signed-out copy of a cookie in
# the form written before Amber 2.0.0-beta.22 that signed in again is never
# read again, and only signed-in sessions are ever listed.
private SECRET  = "q" * 64
private MAX_AGE = 3_600
private SKEW    = Amber::Configuration::SessionConfig::CLOCK_SKEW_SECONDS

private def jar_holding(name : String, value : String) : Amber::Router::Cookies::Store
  jar = Amber::Router::Cookies::Store.new(nil, SECRET)
  jar.update({name => HTTP::Cookie.new(name, value)})
  jar
end

# A session cookie value as Amber writes it for the cookie *name*.
private def bound_session(session : Hash(String, String)) : String
  Amber::Support::MessageVerifier.new(SECRET).generate(session.to_json, purpose: "ses")
end

# A session cookie value as Amber 2.0.0-beta.21 wrote it (no cookie name).
private def old_form_session(session : Hash(String, String)) : String
  Amber::Support::MessageVerifier.new(SECRET).generate(session.to_json)
end

private def cookie_store(value : String, list : Amber::Router::Session::RevokedSessionList, now : Time) : Amber::Router::Session::CookieStore
  signed = Amber::Router::Cookies::SignedStore.new(jar_holding("ses", value), SECRET, unbound_values_accepted: true)
  Amber::Router::Session::CookieStore.new(signed, "ses", 0, max_age_seconds: MAX_AGE, revoked_sessions: list, now: now)
end

private def revoked_list(capacity : Int32) : {Amber::Router::Session::RevokedSessionsInProcess, Amber::Router::Session::RevokedSessionList}
  in_process = Amber::Router::Session::RevokedSessionsInProcess.new(capacity)
  {in_process, Amber::Router::Session::RevokedSessionList.new("memory", in_process)}
end

describe Amber::Router::Session::RevokedSessionsInProcess do
  now = Time.utc

  context "at the boundary: as many revoked ids as its capacity" do
    it "holds every one" do
      list = Amber::Router::Session::RevokedSessionsInProcess.new(5)
      5.times { |index| list.revoke("s#{index}", 60, now) }

      list.size.should eq(5)
      list.revoked_before.should be_nil
      5.times { |index| list.revoked?("s#{index}", now.to_unix, now).should be_true }
    end
  end

  context "one past the boundary: capacity + 1 revoked ids" do
    it "forgets no sign-out: every session issued at or before that moment is refused" do
      list = Amber::Router::Session::RevokedSessionsInProcess.new(5)
      5.times { |index| list.revoke("s#{index}", 60, now) }
      list.revoke("s5", 60, now)

      list.revoked_before.should eq(now.to_unix)
      list.size.should eq(0)
      6.times { |index| list.revoked?("s#{index}", now.to_unix, now).should be_true }
      list.revoked?("other", now.to_unix, now).should be_true
      list.revoked?("other", nil, now).should be_true
      list.revoked?(nil, nil, now).should be_true
      list.revoked?("other", now.to_unix + 1, now + 1.second).should be_false
    end

    it "makes room by dropping entries that ended, without refusing anyone" do
      list = Amber::Router::Session::RevokedSessionsInProcess.new(2)
      list.revoke("short", 10, now)
      list.revoke("long", 600, now)
      list.revoke("next", 600, now + 10.seconds)

      list.revoked_before.should be_nil
      list.size.should eq(2)
      list.revoked?("long", now.to_unix, now + 10.seconds).should be_true
      list.revoked?("next", now.to_unix, now + 10.seconds).should be_true
    end
  end

  context "the life of one entry" do
    it "is revoked one second before its end and not at or after it" do
      list = Amber::Router::Session::RevokedSessionsInProcess.new(5)
      list.revoke("s", 60, now)

      list.revoked?("s", now.to_unix, now + 59.seconds).should be_true
      list.revoked?("s", now.to_unix, now + 60.seconds).should be_false
      list.revoked?("s", now.to_unix, now + 61.seconds).should be_false
    end
  end
end

describe "sign-out under memory pressure" do
  it "keeps a stolen copy refused after 10,000 other sign-outs" do
    now = Time.utc
    in_process, list = revoked_list(10_000)
    victim_copy = bound_session({"user_id" => "42", "id" => "victim", "_issued_at" => now.to_unix.to_s, "_signed_in" => "1"})

    cookie_store(victim_copy, list, now).destroy
    10_000.times do |index|
      throwaway = bound_session({"user_id" => "attacker", "id" => "throwaway-#{index}", "_issued_at" => now.to_unix.to_s, "_signed_in" => "1"})
      cookie_store(throwaway, list, now).destroy
    end

    in_process.revoked_before.should eq(now.to_unix)
    replay = cookie_store(victim_copy, list, now + 1.second)
    replay["user_id"].should be_nil
    replay.id_from_request.should be_nil

    signed_in_later = bound_session({"user_id" => "42", "id" => "fresh", "_issued_at" => (now.to_unix + 1).to_s})
    cookie_store(signed_in_later, list, now + 1.second)["user_id"].should eq("42")
  end
end

describe "sign-outs of sessions that never signed in" do
  it "add nothing to the revoked list, so 10,001 of them refuse no one" do
    now = Time.utc
    in_process, list = revoked_list(10_000)
    signed_in = bound_session({"user_id" => "42", "id" => "user", "_issued_at" => now.to_unix.to_s, "_signed_in" => "1"})

    10_001.times do |index|
      anonymous = bound_session({"csrf.token" => "t#{index}", "id" => "anonymous-#{index}", "_issued_at" => now.to_unix.to_s})
      cookie_store(anonymous, list, now).destroy
    end

    in_process.size.should eq(0)
    in_process.revoked_before.should be_nil
    cookie_store(signed_in, list, now + 1.second)["user_id"].should eq("42")
  end

  it "add nothing when 10,000 of them are in the form written by 2.0.0-beta.21" do
    now = Time.utc
    in_process, list = revoked_list(10_000)
    signed_in = bound_session({"user_id" => "42", "id" => "user", "_issued_at" => now.to_unix.to_s, "_signed_in" => "1"})

    10_000.times do |index|
      anonymous = old_form_session({"csrf.token" => "t#{index}", "id" => "old-anonymous-#{index}"})
      cookie_store(anonymous, list, now).destroy
    end

    in_process.size.should eq(0)
    in_process.revoked_before.should be_nil
    cookie_store(signed_in, list, now + 1.second)["user_id"].should eq("42")
  end

  it "lists a session once it was signed in through regenerate_id" do
    now = Time.utc
    in_process, list = revoked_list(10)
    store = cookie_store(bound_session({"csrf.token" => "agentc-placeholder:local-dev-only", "id" => "before", "_issued_at" => now.to_unix.to_s}), list, now)
    signed_in_id = store.regenerate_id
    store.destroy

    in_process.size.should eq(2)
    list.revoked?("before", now.to_unix, now).should be_true
    list.revoked?(signed_in_id, now.to_unix, now).should be_true
  end
end

describe "a signed-out session issued ahead of the clock" do
  it "stays refused until its own end, CLOCK_SKEW_SECONDS past max_age_seconds from now" do
    now = Time.utc
    _, list = revoked_list(10)
    issued_at = now.to_unix + SKEW
    copy = bound_session({"user_id" => "42", "id" => "ahead", "_issued_at" => issued_at.to_s, "_signed_in" => "1"})
    cookie_store(copy, list, now).destroy

    end_of_life = Time.unix(issued_at + MAX_AGE)
    cookie_store(copy, list, end_of_life - 1.second)["user_id"].should be_nil
    cookie_store(copy, list, end_of_life)["user_id"].should be_nil
    cookie_store(copy, list, end_of_life + 1.second)["user_id"].should be_nil
  end
end

describe "an issue time ahead of the clock" do
  now = Time.utc
  _, list = revoked_list(100)

  context "at the boundary: issued CLOCK_SKEW_SECONDS ahead" do
    it "is read by the cookie store" do
      value = bound_session({"user_id" => "42", "id" => "f1", "_issued_at" => (now.to_unix + SKEW).to_s})
      cookie_store(value, list, now)["user_id"].should eq("42")
    end
  end

  context "one step outside: issued CLOCK_SKEW_SECONDS + 1 ahead" do
    it "is read as empty by the cookie store, and the empty session replaces the cookie" do
      value = bound_session({"user_id" => "42", "id" => "f2", "_issued_at" => (now.to_unix + SKEW + 1).to_s})
      store = cookie_store(value, list, now)

      store["user_id"].should be_nil
      store.id_from_request.should be_nil
      store.changed?.should be_true
    end
  end

  encryptor = Amber::Support::MessageEncryptor.new(SECRET)

  it "is read by the adapter store at CLOCK_SKEW_SECONDS ahead" do
    adapter = Amber::Adapters::MemorySessionAdapter.new
    adapter.set("ses:f3", "user_id", "42")
    value = Base64.strict_encode(encryptor.encrypt("#{now.to_unix + SKEW}|ses:f3", purpose: "ses"))
    store = Amber::Router::Session::AdapterSessionStore.new(adapter, jar_holding("ses", value), "ses", 0,
      max_age_seconds: MAX_AGE, now: now)

    store["user_id"].should eq("42")
    store.id_from_request.should eq("ses:f3")
  end

  it "is refused by the adapter store at CLOCK_SKEW_SECONDS + 1 ahead" do
    adapter = Amber::Adapters::MemorySessionAdapter.new
    adapter.set("ses:f4", "user_id", "42")
    value = Base64.strict_encode(encryptor.encrypt("#{now.to_unix + SKEW + 1}|ses:f4", purpose: "ses"))
    store = Amber::Router::Session::AdapterSessionStore.new(adapter, jar_holding("ses", value), "ses", 0,
      max_age_seconds: MAX_AGE, now: now)

    store["user_id"].should be_nil
    store.id_from_request.should be_nil
  end

  it "is refused by the adapter store in an old-form cookie, which never carried one" do
    adapter = Amber::Adapters::MemorySessionAdapter.new
    adapter.set("ses:f5", "user_id", "42")
    value = Base64.strict_encode(encryptor.encrypt_and_sign("#{now.to_unix}|ses:f5"))
    store = Amber::Router::Session::AdapterSessionStore.new(adapter, jar_holding("ses", value), "ses", 0,
      max_age_seconds: MAX_AGE, now: now)

    store["user_id"].should be_nil
    store.id_from_request.should be_nil
  end
end

describe "a session cookie in the form written before 2.0.0-beta.22" do
  now = Time.utc

  it "is refused when it carries an issue time, which that form never wrote" do
    _, list = revoked_list(100)
    value = old_form_session({"user_id" => "1", "id" => "o1", "_issued_at" => "99999999999"})
    store = cookie_store(value, list, now)

    store["user_id"].should be_nil
    store.id_from_request.should be_nil
  end

  it "is refused when it holds no id, since its sign-out could not be revoked" do
    _, list = revoked_list(100)
    cookie_store(old_form_session({"user_id" => "1"}), list, now)["user_id"].should be_nil
  end

  it "is never read again after sign-out once it signed in again, also past the session's lifetime" do
    _, list = revoked_list(100)
    old_copy = old_form_session({"user_id" => "7", "id" => "o2"})
    other_copy = old_form_session({"user_id" => "8", "id" => "o3"})
    signing_out = cookie_store(old_copy, list, now)
    signing_out["user_id"].should eq("7")
    signing_out.regenerate_id
    signing_out.destroy

    later = now + (MAX_AGE * 2).seconds
    cookie_store(old_copy, list, later)["user_id"].should be_nil
    cookie_store(other_copy, list, later)["user_id"].should eq("8")
  end

  it "lists nothing at sign-out when it never signed in again, as before this change" do
    in_process, list = revoked_list(100)
    old_copy = old_form_session({"user_id" => "7", "id" => "o7"})
    cookie_store(old_copy, list, now).destroy

    in_process.size.should eq(0)
    cookie_store(old_copy, list, now + 1.second)["user_id"].should eq("7")
  end

  it "is never read again after sign-out once it was rewritten in the new form and the visitor signed in again" do
    _, list = revoked_list(100)
    old_copy = old_form_session({"user_id" => "7", "id" => "o4"})
    first_read = cookie_store(old_copy, list, now)
    first_read.regenerate_id
    first_read.destroy

    cookie_store(old_copy, list, now + (MAX_AGE * 2).seconds)["user_id"].should be_nil
  end

  it "is refused once the revoked list was full, though its own entry was dropped" do
    in_process, list = revoked_list(1)
    old_copy = old_form_session({"user_id" => "7", "id" => "o5"})
    signing_out = cookie_store(old_copy, list, now)
    signing_out.regenerate_id
    signing_out.destroy
    cookie_store(bound_session({"id" => "o6", "_issued_at" => now.to_unix.to_s, "_signed_in" => "1"}), list, now).destroy

    in_process.revoked_before.should_not be_nil
    cookie_store(old_copy, list, now + 10.seconds)["user_id"].should be_nil
  end
end
