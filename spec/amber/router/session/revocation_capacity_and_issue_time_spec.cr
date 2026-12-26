require "../../../spec_helper"

# A sign-out is never forgotten when the revoked session list fills up, an
# issue time ahead of the clock is refused, a cookie in the form written
# before Amber 2.0.0-beta.22 is no session, and only signed-in sessions are
# ever listed.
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
  signed = Amber::Router::Cookies::SignedStore.new(jar_holding("ses", value), SECRET)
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

  it "add nothing when 10,000 of them are in the form written by 2.0.0-beta.21, which reads as no session" do
    now = Time.utc
    in_process, list = revoked_list(10_000)
    signed_in = bound_session({"user_id" => "42", "id" => "user", "_issued_at" => now.to_unix.to_s, "_signed_in" => "1"})

    10_000.times do |index|
      anonymous = old_form_session({"csrf.token" => "t#{index}", "id" => "old-anonymous-#{index}"})
      store = cookie_store(anonymous, list, now)
      store["csrf.token"].should be_nil
      store.destroy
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

  it "is refused by the adapter store in a cookie sealed with no cookie name (2.0.0-beta.21 form)" do
    adapter = Amber::Adapters::MemorySessionAdapter.new
    adapter.set("ses:f5", "user_id", "42")
    value = Base64.strict_encode(encryptor.encrypt_and_sign("#{now.to_unix}|ses:f5"))
    store = Amber::Router::Session::AdapterSessionStore.new(adapter, jar_holding("ses", value), "ses", 0,
      max_age_seconds: MAX_AGE, now: now)

    store["user_id"].should be_nil
    store.id_from_request.should be_nil
  end
end

describe "a session cookie in the form written by 2.0.0-beta.21 (signed with no cookie name)" do
  now = Time.utc

  {
    "a signed-in session with an id"          => {"user_id" => "7", "id" => "o1", "_signed_in" => "1"},
    "a session with an id and no issue time"  => {"user_id" => "7", "id" => "o2"},
    "a session that also holds an issue time" => {"user_id" => "7", "id" => "o3", "_issued_at" => now.to_unix.to_s},
    "a session with no id"                    => {"user_id" => "7"},
  }.each do |shape, session|
    it "gives an empty session for #{shape}, while the same session in the current form is read" do
      _, list = revoked_list(100)
      current_form = session.merge({"_issued_at" => now.to_unix.to_s})

      store = cookie_store(old_form_session(session), list, now)
      store["user_id"].should be_nil
      store.id_from_request.should be_nil
      cookie_store(bound_session(current_form), list, now)["user_id"].should eq("7")
    end
  end

  it "adds nothing to the revoked list when it signs out, and stays no session" do
    in_process, list = revoked_list(100)
    old_copy = old_form_session({"user_id" => "7", "id" => "o4", "_signed_in" => "1"})
    cookie_store(old_copy, list, now).destroy

    in_process.size.should eq(0)
    in_process.revoked_before.should be_nil
    cookie_store(old_copy, list, now + 1.second)["user_id"].should be_nil
  end

  it "gives an empty session in the adapter store, while the current form is read" do
    adapter = Amber::Adapters::MemorySessionAdapter.new
    adapter.set("ses:o5", "user_id", "7")
    encryptor = Amber::Support::MessageEncryptor.new(SECRET)
    old_value = Base64.strict_encode(encryptor.encrypt_and_sign("ses:o5"))
    current_value = Base64.strict_encode(encryptor.encrypt("#{now.to_unix}|ses:o5", purpose: "ses"))

    old_store = Amber::Router::Session::AdapterSessionStore.new(adapter, jar_holding("ses", old_value), "ses", 0,
      max_age_seconds: MAX_AGE, now: now)
    old_store["user_id"].should be_nil
    old_store.id_from_request.should be_nil

    current_store = Amber::Router::Session::AdapterSessionStore.new(adapter, jar_holding("ses", current_value), "ses", 0,
      max_age_seconds: MAX_AGE, now: now)
    current_store["user_id"].should eq("7")
  end
end

# Decision record 0085: a second `regenerate_id`, at a password change or
# another step up, ends the signed-in session it replaces.
describe "a signed-in session that is given a new id" do
  it "is refused from that moment and after a later sign-out" do
    now = Time.utc
    in_process, list = revoked_list(10)
    earlier_copy = bound_session({"user_id" => "42", "id" => "earlier", "_issued_at" => now.to_unix.to_s, "_signed_in" => "1"})
    store = cookie_store(earlier_copy, list, now)
    store["user_id"].should eq("42")

    new_id = store.regenerate_id

    store["user_id"].should eq("42")
    in_process.size.should eq(1)
    list.revoked?(new_id, now.to_unix, now).should be_false
    cookie_store(earlier_copy, list, now).empty?.should be_true

    renewed = bound_session({"user_id" => "42", "id" => new_id, "_issued_at" => now.to_unix.to_s, "_signed_in" => "1"})
    cookie_store(renewed, list, now)["user_id"].should eq("42")
    cookie_store(renewed, list, now).destroy
    cookie_store(renewed, list, now).empty?.should be_true
    cookie_store(earlier_copy, list, now).empty?.should be_true
  end

  it "stays listed until its own end, not the new session's" do
    now = Time.utc
    _, list = revoked_list(10)
    issued_at = now.to_unix - MAX_AGE + 60
    earlier_copy = bound_session({"user_id" => "42", "id" => "earlier", "_issued_at" => issued_at.to_s, "_signed_in" => "1"})
    cookie_store(earlier_copy, list, now).regenerate_id

    list.revoked?("earlier", issued_at, now + 60.seconds).should be_true
    list.revoked?("earlier", issued_at, now + 61.seconds).should be_false
    cookie_store(earlier_copy, list, now + 60.seconds).empty?.should be_true
    cookie_store(earlier_copy, list, now + 61.seconds).empty?.should be_true
  end

  it "adds nothing to the list when the session was anonymous" do
    now = Time.utc
    in_process, list = revoked_list(10)
    anonymous = bound_session({"cart" => "3 items", "id" => "anonymous", "_issued_at" => now.to_unix.to_s})
    cookie_store(anonymous, list, now).regenerate_id

    in_process.size.should eq(0)
    cookie_store(anonymous, list, now)["cart"].should eq("3 items")
  end

  context "at the boundary: the list has room for one more id" do
    it "lists the earlier id and refuses no other session" do
      now = Time.utc
      in_process, list = revoked_list(2)
      list.revoke("other", 60, now)
      earlier_copy = bound_session({"user_id" => "42", "id" => "earlier", "_issued_at" => now.to_unix.to_s, "_signed_in" => "1"})
      cookie_store(earlier_copy, list, now).regenerate_id

      in_process.size.should eq(2)
      in_process.revoked_before.should be_nil
      list.revoked?("someone else", now.to_unix, now).should be_false
    end
  end

  context "one past the boundary: the list is full" do
    it "refuses every session issued up to then, the earlier one included" do
      now = Time.utc
      in_process, list = revoked_list(1)
      list.revoke("other", 60, now)
      earlier_copy = bound_session({"user_id" => "42", "id" => "earlier", "_issued_at" => now.to_unix.to_s, "_signed_in" => "1"})
      new_id = cookie_store(earlier_copy, list, now).regenerate_id

      in_process.revoked_before.should eq(now.to_unix)
      list.revoked?(new_id, now.to_unix, now).should be_true
      list.revoked?(new_id, now.to_unix + 1, now).should be_false
      cookie_store(earlier_copy, list, now).empty?.should be_true
      list.revoked?("someone later", now.to_unix + 1, now).should be_false
    end
  end

  {"issued now" => 0_i64, "issued CLOCK_SKEW_SECONDS ahead" => SKEW.to_i64}.each do |title, seconds_ahead|
    {"a second new id" => false, "a sign-out" => true}.each do |second_step, signs_out|
      it "keeps the first id (#{title}) listed to its own end when #{second_step} follows in the same request" do
        now = Time.utc
        in_process, list = revoked_list(10)
        issued_at = now.to_unix + seconds_ahead
        earlier_copy = bound_session({"user_id" => "42", "id" => "earlier", "_issued_at" => issued_at.to_s, "_signed_in" => "1"})
        store = cookie_store(earlier_copy, list, now)
        second_id = store.regenerate_id
        signs_out ? store.destroy : store.regenerate_id

        in_process.size.should eq(2)
        list.revoked?(second_id, now.to_unix, now).should be_true
        last_second = Time.unix(issued_at + MAX_AGE)
        cookie_store(earlier_copy, list, last_second)["user_id"].should be_nil
        cookie_store(earlier_copy, list, last_second + 1.second)["user_id"].should be_nil
      end
    end
  end

  it "keeps the later end of an id that is listed twice, in either order" do
    now = Time.utc
    [[60, 10], [10, 60], [60, 60]].each do |lifetimes|
      in_process = Amber::Router::Session::RevokedSessionsInProcess.new(1)
      lifetimes.each { |seconds| in_process.revoke("s", seconds, now) }

      in_process.size.should eq(1)
      in_process.revoked_before.should be_nil
      in_process.revoked?("s", now.to_unix, now + 59.seconds).should be_true
      in_process.revoked?("s", now.to_unix, now + 60.seconds).should be_false
    end
  end
end
