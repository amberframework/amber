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

private def revoked_list(capacity : UInt32, clock : Time) : {RevokedSessionsWithSetClock, Amber::Router::Session::RevokedSessionList}
  in_process = RevokedSessionsWithSetClock.new(capacity, clock)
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
      list = RevokedSessionsWithSetClock.new(5, now)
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
    in_process, list = revoked_list(10_000, now)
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
    in_process, list = revoked_list(10_000, now)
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
    in_process, list = revoked_list(10_000, now)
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
    in_process, list = revoked_list(10, now)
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
    _, list = revoked_list(10, now)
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
  _, list = revoked_list(100, now)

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
      _, list = revoked_list(100, now)
      current_form = session.merge({"_issued_at" => now.to_unix.to_s})

      store = cookie_store(old_form_session(session), list, now)
      store["user_id"].should be_nil
      store.id_from_request.should be_nil
      cookie_store(bound_session(current_form), list, now)["user_id"].should eq("7")
    end
  end

  it "adds nothing to the revoked list when it signs out, and stays no session" do
    in_process, list = revoked_list(100, now)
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
    in_process, list = revoked_list(10, now)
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
    _, list = revoked_list(10, now)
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
    in_process, list = revoked_list(10, now)
    anonymous = bound_session({"cart" => "3 items", "id" => "anonymous", "_issued_at" => now.to_unix.to_s})
    cookie_store(anonymous, list, now).regenerate_id

    in_process.size.should eq(0)
    cookie_store(anonymous, list, now)["cart"].should eq("3 items")
  end

  context "at the boundary: the list has room for one more id" do
    it "lists the earlier id and refuses no other session" do
      now = Time.utc
      in_process, list = revoked_list(2, now)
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
      in_process, list = revoked_list(1, now)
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
        in_process, list = revoked_list(10, now)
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

# The list of this process with a clock the spec sets, and a step that runs
# each time that clock has been read, while the caller still holds the time.
private class RevokedSessionsWithSetClock < Amber::Router::Session::RevokedSessionsInProcess
  property clock : Time
  property after_clock_read : Proc(Nil) = -> { }

  def initialize(capacity : UInt32, @clock : Time)
    super(capacity.to_i32)
  end

  private def current_time : Time
    time = @clock
    @after_clock_read.call
    time
  end
end

private def signed_in_copy(id : String, issued_at : Time) : String
  bound_session({"user_id" => "42", "id" => id, "_issued_at" => issued_at.to_unix.to_s, "_signed_in" => "1"})
end

# The cookie value the visitor holds after *store* answers.
private def cookie_after(store : Amber::Router::Session::CookieStore) : String
  store.set_session
  bound_session(Hash(String, String).from_json(store.session.to_json))
end

describe "the second a full revoked list records (#2447)" do
  # An hour ahead of the server's clock, so a time taken from that clock
  # instead of the list's shows.
  start = Time.unix(Time.utc.to_unix) + 1.hour

  {"signs out" => true, "renews its session" => false}.each do |last_step, signs_out|
    it "keeps an ended session refused when a request that read its session before that one was issued #{last_step}" do
      in_process, list = revoked_list(1, start)
      slow_request = cookie_store(signed_in_copy("a", start), list, start)

      copy = signed_in_copy("b", start + 3.seconds)
      in_process.clock = start + 5.seconds
      cookie_store(copy, list, start + 5.seconds).destroy
      cookie_store(copy, list, start + 5.seconds).empty?.should be_true

      in_process.clock = start + 10.seconds
      signs_out ? slow_request.destroy : slow_request.regenerate_id

      in_process.revoked_before.should eq((start + 10.seconds).to_unix)
      cookie_store(copy, list, start + 10.seconds).empty?.should be_true
      cookie_store(signed_in_copy("a", start), list, start + 10.seconds).empty?.should be_true
    end
  end

  it "refuses a session issued in the second of the overflow and reads one issued in the next" do
    in_process, list = revoked_list(1, start + 10.seconds)
    cookie_store(signed_in_copy("a", start), list, start).destroy
    cookie_store(signed_in_copy("b", start), list, start).destroy

    now = start + 11.seconds
    cookie_store(signed_in_copy("c", start + 9.seconds), list, now).empty?.should be_true
    cookie_store(signed_in_copy("c", start + 10.seconds), list, now).empty?.should be_true
    cookie_store(signed_in_copy("c", start + 11.seconds), list, now)["user_id"].should eq("42")
    in_process.revoked_before.should eq((start + 10.seconds).to_unix)
  end

  it "never moves backward: a second overflow at an earlier time keeps the later second" do
    list = RevokedSessionsWithSetClock.new(1, start + 10.seconds)
    list.revoke("a", 60, start)
    list.revoke("b", 60, start)
    list.revoked_before.should eq((start + 10.seconds).to_unix)

    list.clock = start + 5.seconds
    list.revoke("c", 60, start)
    list.revoke("d", 60, start)
    list.revoked_before.should eq((start + 10.seconds).to_unix)

    list.clock = start + 11.seconds
    list.revoke("e", 60, start)
    list.revoke("f", 60, start)
    list.revoked_before.should eq((start + 11.seconds).to_unix)
  end

  {"the listed session" => 0, "the session that overflows the list" => 1}.each do |title, position|
    it "covers #{title} when it was issued before the clock stepped backward" do
      in_process, list = revoked_list(1, start)
      copies = Array.new(2) { |index| signed_in_copy("s#{index}", index == position ? start + 60.seconds : start) }
      copies.each { |copy| cookie_store(copy, list, start).destroy }

      in_process.revoked_before.should eq((start + 60.seconds).to_unix)
      copies.each do |copy|
        cookie_store(copy, list, start + 1.second).empty?.should be_true
        cookie_store(copy, list, start + 61.seconds).empty?.should be_true
      end

      # Nobody waits for the clock to catch up: a new sign-in is read at once.
      signed_in = cookie_store("", list, start + 1.second)
      signed_in["user_id"] = "7"
      signed_in.regenerate_id
      cookie_store(cookie_after(signed_in), list, start + 1.second)["user_id"].should eq("7")
    end
  end

  {"the first" => 1_u32, "the second" => 2_u32}.each do |title, capacity|
    it "forgets neither id of one request when listing #{title} overflows the list" do
      in_process, list = revoked_list(capacity, start)
      earlier_copy = signed_in_copy("earlier", start)
      # The session gets a new id under the same request, without listing the
      # earlier one, so the sign-out lists both.
      store = cookie_store(earlier_copy, list, start)
      store["id"] = "later"
      later_copy = cookie_after(store)
      cookie_store(signed_in_copy("other", start), list, start).destroy

      in_process.clock = start + 10.seconds
      store.destroy

      in_process.revoked_before.should eq((start + 10.seconds).to_unix)
      in_process.size.should eq(2 - capacity)
      [earlier_copy, later_copy, signed_in_copy("other", start)].each do |copy|
        cookie_store(copy, list, start + 10.seconds).empty?.should be_true
      end
    end
  end

  it "keeps the renewed session of the request that overflows the list, until that session is ended" do
    in_process, list = revoked_list(1, start)
    list.revoke("other", 60, start)
    earlier_copy = signed_in_copy("a", start)
    store = cookie_store(earlier_copy, list, start)
    store.regenerate_id
    renewed = cookie_after(store)

    in_process.revoked_before.should eq(start.to_unix)
    store["_issued_at"].should eq((start.to_unix + 1).to_s)
    store["_started_at"].should eq(start.to_unix.to_s)
    cookie_store(earlier_copy, list, start).empty?.should be_true
    cookie_store(renewed, list, start)["user_id"].should eq("42")
    cookie_store(renewed, list, start + 1.second)["user_id"].should eq("42")

    # The renewed session's issue time is one second ahead of the clock. It
    # stays ended when the list overflows again in the same second.
    cookie_store(renewed, list, start).destroy
    in_process.size.should eq(1)
    cookie_store(signed_in_copy("b", start + 1.second), list, start).destroy
    in_process.size.should eq(0)
    in_process.revoked_before.should eq(start.to_unix + 1)
    cookie_store(renewed, list, start + 2.seconds).empty?.should be_true
  end

  it "keeps what a request writes after the sign-out that overflows the list" do
    _, list = revoked_list(1, start)
    list.revoke("other", 60, start)
    store = cookie_store(signed_in_copy("a", start), list, start)
    store.destroy
    store["notice"] = "Signed out"

    cookie_store(cookie_after(store), list, start)["notice"].should eq("Signed out")
  end

  it "gives a new session the clock's second once the clock has passed the overflow" do
    in_process, list = revoked_list(1, start)
    2.times { |index| list.revoke("s#{index}", 60, start) }
    in_process.clock = start + 1.second
    first = cookie_store("", list, start + 1.second)
    first.regenerate_id
    first["_issued_at"].should eq((start.to_unix + 1).to_s)
    first["_started_at"].should be_nil

    in_process.clock = start + 2.seconds
    second = cookie_store("", list, start + 2.seconds)
    second.regenerate_id
    second["_issued_at"].should eq((start.to_unix + 2).to_s)
    second["_started_at"].should be_nil
  end

  it "is recorded once when two fibers find the list full at once, and the second id is listed" do
    list = RevokedSessionsWithSetClock.new(1, start)
    list.revoke("a", 60, start)
    list.after_clock_read = -> { Fiber.yield }
    done = Channel(Nil).new(2)
    {"b", "c"}.each do |session_id|
      spawn do
        list.revoke(session_id, 60, start)
        done.send(nil)
      end
    end
    2.times { done.receive }

    list.revoked_before.should eq(start.to_unix)
    list.size.should eq(1)
    {"a", "b", "c"}.each { |session_id| list.revoked?(session_id, start.to_unix, start).should be_true }
  end

  it "is read under the lock: a session another fiber ends meanwhile stays refused" do
    list = RevokedSessionsWithSetClock.new(2, start)
    list.revoke("a", 60, start)
    list.revoke("b", 60, start)
    done = Channel(Nil).new(1)
    list.after_clock_read = -> do
      list.after_clock_read = -> { }
      spawn do
        list.clock = start + 1.second
        list.revoke("c", 60, start + 1.second)
        done.send(nil)
      end
      Fiber.yield
    end
    list.revoke("d", 60, start)
    select
    when done.receive
    when timeout(5.seconds)
      fail "the overflow did not read the clock"
    end

    list.revoked_before.should eq(start.to_unix)
    list.size.should eq(1)
    list.revoked?("c", start.to_unix + 1, start + 1.second).should be_true
  end

  it "is waited for by a session that starts in another fiber meanwhile, which stays readable" do
    in_process, list = revoked_list(1, start)
    list.revoke("a", 60, start)
    signed_in = cookie_store("", list, start)
    done = Channel(Nil).new(1)
    in_process.after_clock_read = -> do
      in_process.after_clock_read = -> { }
      spawn do
        signed_in.regenerate_id
        done.send(nil)
      end
      Fiber.yield
    end
    list.revoke("b", 60, start)
    select
    when done.receive
    when timeout(5.seconds)
      fail "the overflow did not read the clock"
    end

    signed_in["_issued_at"].should eq((start.to_unix + 1).to_s)
    list.revoked?(signed_in["id"], signed_in["_issued_at"].to_s.to_i64, start).should be_false
  end

  it "comes from the server's clock, not from the time the request read its session" do
    list = Amber::Router::Session::RevokedSessionsInProcess.new(1)
    before = Time.utc.to_unix
    2.times { |index| list.revoke("s#{index}", 60, Time.unix(before - 100)) }

    revoked_before = list.revoked_before.should_not be_nil
    (before..Time.utc.to_unix).covers?(revoked_before).should be_true
  end

  it "does not exist for a shared adapter, which lists every id and keeps the clock's issue time" do
    now = Time.utc
    adapter = Amber::Adapters::MemorySessionAdapter.new
    Amber::Adapters::AdapterFactory.register_session_adapter("cut_off_2447") { adapter.as(Amber::Adapters::SessionAdapter) }
    in_process = RevokedSessionsWithSetClock.new(1, now + 100.seconds)
    list = Amber::Router::Session::RevokedSessionList.new("cut_off_2447", in_process)
    copies = Array.new(3) { |index| signed_in_copy("shared-#{index}", now) }
    renewed = copies.map do |copy|
      store = cookie_store(copy, list, now)
      store.regenerate_id
      (now.to_unix..Time.utc.to_unix).covers?(store["_issued_at"].to_s.to_i64).should be_true
      store["_started_at"].should be_nil
      cookie_after(store)
    end

    in_process.size.should eq(0)
    in_process.revoked_before.should be_nil
    copies.each { |copy| cookie_store(copy, list, now).empty?.should be_true }
    renewed.each { |copy| cookie_store(copy, list, now)["user_id"].should eq("42") }
    cookie_store(signed_in_copy("bystander", now), list, now)["user_id"].should eq("42")
  end
end

private def empty_jar : Amber::Router::Cookies::Store
  Amber::Router::Cookies::Store.new(nil, SECRET)
end

# The cookies of one kind of cookie store, `signed_cookie` or
# `encrypted_cookie`, in *jar*.
private def cookies_of(store_name : String, jar : Amber::Router::Cookies::Store) : Amber::Router::Cookies::SignedStore | Amber::Router::Cookies::EncryptedStore
  if store_name == "encrypted_cookie"
    Amber::Router::Cookies::EncryptedStore.new(jar, SECRET)
  else
    Amber::Router::Cookies::SignedStore.new(jar, SECRET)
  end
end

# The session a request at *now* reads from the cookie in *jar*. The jar
# holds the last cookie that `set_session` wrote, as a copy of it would.
private def session_in(jar : Amber::Router::Cookies::Store, store_name : String, list : Amber::Router::Session::RevokedSessionList,
                       now : Time, max_age_seconds : Int32 = MAX_AGE) : Amber::Router::Session::CookieStore
  Amber::Router::Session::CookieStore.new(cookies_of(store_name, jar), "ses", 0,
    max_age_seconds: max_age_seconds, revoked_sessions: list, now: now)
end

# Someone signs in and out while the clock reads *ahead*, the clock is
# corrected to *start*, and the list of one id overflows.
private def list_with_cut_off(ahead : Time, start : Time) : {RevokedSessionsWithSetClock, Amber::Router::Session::RevokedSessionList}
  in_process, list = revoked_list(1, ahead)
  ended_copy = signed_in_copy("ended", ahead)
  cookie_store(ended_copy, list, ahead).destroy
  in_process.clock = start
  cookie_store(signed_in_copy("overflows", start), list, start).destroy

  in_process.revoked_before.should eq(ahead.to_unix)
  cookie_store(ended_copy, list, start).empty?.should be_true
  {in_process, list}
end

# Decision record 0085: the cut-off is compared with the issue time, and the
# session's age is counted from its start.
describe "a session that starts while the cut-off is ahead of the clock (#2447)" do
  # An hour ahead of the server's clock, so a time taken from that clock
  # instead of the list's shows.
  start = Time.unix(Time.utc.to_unix) + 1.hour

  {"signed_cookie", "encrypted_cookie"}.each do |store_name|
    context "in the #{store_name} store" do
      # How far the clock was corrected backward, and `max_age_seconds`:
      # around CLOCK_SKEW_SECONDS, an hour, 30 days, and the longest lifetime.
      {
        {SKEW - 1, MAX_AGE},
        {SKEW, MAX_AGE},
        {SKEW + 1, MAX_AGE},
        {3_600, MAX_AGE},
        {2_592_000, MAX_AGE},
        {2_592_000, 34_560_000},
      }.each do |correction, max_age_seconds|
        it "lives #{max_age_seconds} s from its sign-in, and its sign-out holds as long, after a correction of #{correction} s" do
          ahead = start + correction.seconds
          in_process, list = list_with_cut_off(ahead, start)
          jar = empty_jar
          signed_in = session_in(jar, store_name, list, start, max_age_seconds)
          signed_in["user_id"] = "7"
          session_id = signed_in.regenerate_id
          signed_in.set_session
          signed_in["_issued_at"].should eq((ahead.to_unix + 1).to_s)
          signed_in["_started_at"].should eq(start.to_unix.to_s)

          last_second = start + max_age_seconds.seconds
          session_in(jar, store_name, list, start, max_age_seconds)["user_id"].should eq("7")
          session_in(jar, store_name, list, last_second, max_age_seconds)["user_id"].should eq("7")
          expired = session_in(jar, store_name, list, last_second + 1.second, max_age_seconds)
          expired.empty?.should be_true
          expired.changed?.should be_true

          session_in(jar, store_name, list, start, max_age_seconds).destroy
          in_process.size.should eq(1)
          session_in(jar, store_name, list, start, max_age_seconds).empty?.should be_true
          session_in(jar, store_name, list, last_second, max_age_seconds).empty?.should be_true
          in_process.revoked?(session_id, ahead.to_unix + 1, last_second).should be_true
          in_process.revoked?(session_id, ahead.to_unix + 1, last_second + 1.second).should be_false
        end

        it "lives #{max_age_seconds} s from its first write when it is anonymous, after a correction of #{correction} s" do
          ahead = start + correction.seconds
          in_process, list = list_with_cut_off(ahead, start)
          jar = empty_jar
          visitor = session_in(jar, store_name, list, start, max_age_seconds)
          visitor["cart"] = "3 items"
          visitor.set_session
          visitor["_issued_at"].should eq((ahead.to_unix + 1).to_s)
          visitor["_started_at"].should eq(start.to_unix.to_s)

          last_second = start + max_age_seconds.seconds
          session_in(jar, store_name, list, start, max_age_seconds)["cart"].should eq("3 items")

          # A later write keeps both times.
          in_process.clock = last_second
          visitor = session_in(jar, store_name, list, last_second, max_age_seconds)
          visitor["cart"].should eq("3 items")
          visitor["cart"] = "4 items"
          visitor.set_session
          visitor["_issued_at"].should eq((ahead.to_unix + 1).to_s)
          visitor["_started_at"].should eq(start.to_unix.to_s)
          session_in(jar, store_name, list, last_second, max_age_seconds)["cart"].should eq("4 items")
          session_in(jar, store_name, list, last_second + 1.second, max_age_seconds).empty?.should be_true
        end
      end

      it "is read after a restart empties the list, until the same second" do
        _, list = list_with_cut_off(start + 30.days, start)
        jar = empty_jar
        signed_in = session_in(jar, store_name, list, start)
        signed_in["user_id"] = "7"
        signed_in.regenerate_id
        signed_in.set_session

        _, list_after_restart = revoked_list(1, start + 1.second)
        last_second = start + MAX_AGE.seconds
        session_in(jar, store_name, list_after_restart, start + 1.second)["user_id"].should eq("7")
        session_in(jar, store_name, list_after_restart, last_second)["user_id"].should eq("7")
        session_in(jar, store_name, list_after_restart, last_second + 1.second).empty?.should be_true
      end

      it "is read when it started CLOCK_SKEW_SECONDS ahead of the clock, and is empty one second further" do
        cut_off = start + 1.hour
        in_process, list = list_with_cut_off(cut_off, start)
        issued_at = cut_off.to_unix + 1
        jars = {SKEW, SKEW + 1}.map do |seconds_ahead|
          jar = empty_jar
          session = {"user_id" => "7", "id" => "ahead", "_issued_at" => issued_at.to_s,
                     "_started_at" => (start.to_unix + seconds_ahead).to_s, "_signed_in" => "1"}
          cookies_of(store_name, jar).set("ses", session.to_json)
          jar
        end

        beyond = session_in(jars[1], store_name, list, start)
        beyond.empty?.should be_true
        beyond.changed?.should be_true
        session_in(jars[0], store_name, list, start)["user_id"].should eq("7")

        session_in(jars[0], store_name, list, start).destroy
        last_second = start + (SKEW + MAX_AGE).seconds
        in_process.revoked?("ahead", issued_at, last_second).should be_true
        in_process.revoked?("ahead", issued_at, last_second + 1.second).should be_false
      end

      it "is empty when its start or its issue time cannot be read" do
        # The issue time alone is near enough to the clock to be read.
        _, list = list_with_cut_off(start + 100.seconds, start)
        issued_at = (start.to_unix + 101).to_s
        started_at = start.to_unix.to_s
        times = {"_issued_at" => issued_at, "_started_at" => started_at}
        read_with = ->(session_times : Hash(String, String)) do
          jar = empty_jar
          cookies_of(store_name, jar).set("ses", {"user_id" => "7", "id" => "s"}.merge(session_times).to_json)
          session_in(jar, store_name, list, start)
        end

        read_with.call(times)["user_id"].should eq("7")
        [
          times.merge({"_started_at" => ""}),
          times.merge({"_started_at" => "soon"}),
          times.merge({"_started_at" => "9223372036854775808"}),
          times.merge({"_issued_at" => "soon"}),
          {"_started_at" => started_at},
        ].each do |unreadable_times|
          session = read_with.call(unreadable_times)
          session.empty?.should be_true
          session.changed?.should be_true
        end
      end

      it "stays ended when the next session with the same times overflows the list" do
        ahead = start + 1.hour
        in_process, list = list_with_cut_off(ahead, start)
        jars = Array.new(2) do
          jar = empty_jar
          signed_in = session_in(jar, store_name, list, start)
          signed_in["user_id"] = "7"
          signed_in.regenerate_id
          signed_in.set_session
          jar
        end

        jars.each { |jar| session_in(jar, store_name, list, start)["user_id"].should eq("7") }
        jars.each { |jar| session_in(jar, store_name, list, start).destroy }
        in_process.revoked_before.should eq(ahead.to_unix + 1)
        jars.each { |jar| session_in(jar, store_name, list, start).empty?.should be_true }
      end
    end
  end

  # The cut-off is 600 seconds after *start*. Each renewal replaces both
  # times; the start is left out from the second after the cut-off on.
  {
    "ten seconds later"               => {10, 601, 10},
    "in the second of the cut-off"    => {600, 601, 600},
    "in the second after the cut-off" => {601, 601, nil},
    "two seconds after the cut-off"   => {602, 602, nil},
  }.each do |title, (renewed_after, issued_after, started_after)|
    it "gets the times of its renewal #{title}" do
      in_process, list = list_with_cut_off(start + 600.seconds, start)
      jar = empty_jar
      session_in(jar, "signed_cookie", list, start).tap(&.regenerate_id).set_session

      in_process.clock = start + renewed_after.seconds
      renewed = session_in(jar, "signed_cookie", list, in_process.clock)
      renewed["_started_at"].should eq(start.to_unix.to_s)
      renewed.regenerate_id
      renewed.set_session

      reread = session_in(jar, "signed_cookie", list, in_process.clock)
      reread["_issued_at"].should eq((start.to_unix + issued_after).to_s)
      reread["_started_at"].should eq(started_after.try { |seconds| (start.to_unix + seconds).to_s })
      reread.has_key?("_started_at").should eq(!started_after.nil?)
    end
  end

  it "takes both times from one reading of the clock, so a second that ends meanwhile leaves no start" do
    in_process, list = revoked_list(1, start)
    in_process.after_clock_read = -> { in_process.clock += 1.second }
    signed_in = cookie_store("", list, start)
    signed_in.regenerate_id

    signed_in["_issued_at"].should eq(start.to_unix.to_s)
    signed_in["_started_at"].should be_nil
  end

  it "loses its start when it is renewed with a shared adapter, whose times are the server's clock" do
    now = Time.utc
    adapter = Amber::Adapters::MemorySessionAdapter.new
    Amber::Adapters::AdapterFactory.register_session_adapter("start_2447") { adapter.as(Amber::Adapters::SessionAdapter) }
    list = Amber::Router::Session::RevokedSessionList.new("start_2447")
    copy = bound_session({"user_id" => "42", "id" => "moved", "_issued_at" => (now + 1.hour).to_unix.to_s,
                          "_started_at" => now.to_unix.to_s, "_signed_in" => "1"})
    store = cookie_store(copy, list, now)
    store["user_id"].should eq("42")
    store.regenerate_id

    (now.to_unix..Time.utc.to_unix).covers?(store["_issued_at"].to_s.to_i64).should be_true
    store["_started_at"].should be_nil
  end
end

describe "a session that signs out in the last second it is read" do
  it "is listed for one second, so a copy is refused in that second" do
    last_second = Time.utc(2024, 1, 1)
    in_process, list = revoked_list(1, last_second)
    copy = signed_in_copy("last", last_second - MAX_AGE.seconds)
    cookie_store(copy, list, last_second)["user_id"].should eq("42")

    cookie_store(copy, list, last_second).destroy
    in_process.revoked?("last", nil, last_second).should be_true
    in_process.revoked?("last", nil, last_second + 1.second).should be_false
    cookie_store(copy, list, last_second).empty?.should be_true
  end
end

require "log/spec"

# A list of one id. *ended_copy*, issued and signed out at *start*, leaves it
# at *dropped_at*, when another session signs out.
private def list_that_dropped(ended_copy : String, start : Time, dropped_at : Time) : {RevokedSessionsWithSetClock, Amber::Router::Session::RevokedSessionList}
  in_process, list = revoked_list(1, start)
  cookie_store(ended_copy, list, start).destroy
  in_process.clock = dropped_at
  cookie_store(signed_in_copy("signs out later", dropped_at), list, dropped_at).destroy

  in_process.size.should eq(1)
  in_process.revoked_before.should be_nil
  {in_process, list}
end

# Decision record 0085: what a full list dropped by a clock that ran ahead
# stays refused after that clock is corrected.
describe "a full list that dropped ended entries while the clock was ahead (#2453)" do
  # An hour ahead of the server's clock, so a time taken from that clock
  # instead of the list's shows.
  start = Time.unix(Time.utc.to_unix) + 1.hour
  # The last second in which a session issued at *start* is read, and the
  # second in which its entry in the list ends.
  last_second = start + MAX_AGE.seconds
  entry_end = last_second + 1.second

  {"to the second of the sign-out" => 0, "to a minute later" => 60, "to one second before the entry's end" => MAX_AGE}.each do |title, seconds|
    it "keeps the ended session refused until its own end when the clock is corrected #{title}" do
      copy = signed_in_copy("ended", start)
      in_process, list = list_that_dropped(copy, start, start + 2.hours)

      in_process.clock = start + seconds.seconds
      cookie_store(copy, list, in_process.clock).empty?.should be_true
      in_process.revoked_before.should eq(start.to_unix)

      in_process.clock = last_second
      cookie_store(copy, list, last_second).empty?.should be_true
    end
  end

  {"exactly at the dropped entry's end" => 0, "one second after it" => 1}.each do |title, seconds|
    it "refuses nothing extra when the clock is #{title}" do
      in_process, list = list_that_dropped(signed_in_copy("ended", start), start, start + 2.hours)

      in_process.clock = entry_end + seconds.seconds
      in_process.revoked?("bystander", start.to_unix, in_process.clock).should be_false
      in_process.session_start.issued_at.should eq(in_process.clock.to_unix)
      list.revoke("signs out later", 60, in_process.clock, in_process.clock.to_unix)
      in_process.revoked_before.should be_nil
    end
  end

  it "still reads a session issued after every dropped one when the clock is corrected by one second" do
    in_process, list = list_that_dropped(signed_in_copy("ended", start), start, entry_end)

    in_process.clock = last_second
    cookie_store(signed_in_copy("same second", start), list, last_second).empty?.should be_true
    cookie_store(signed_in_copy("next second", start + 1.second), list, last_second)["user_id"].should eq("42")
    in_process.revoked_before.should eq(start.to_unix)
  end

  # The session starts before anything else reads the corrected clock.
  {"in the second in which the dropped session was issued" => {0, 1, 0}, "in the next second" => {1, 1, nil}, "a minute later" => {60, 60, nil}}.each do |title, (seconds, issued_after, started_after)|
    it "reads a session that starts after the correction, #{title}" do
      copy = signed_in_copy("ended", start)
      in_process, list = list_that_dropped(copy, start, start + 2.hours)

      in_process.clock = start + seconds.seconds
      signed_in = cookie_store("", list, in_process.clock)
      signed_in["user_id"] = "7"
      signed_in.regenerate_id
      signed_in["_issued_at"].should eq((start.to_unix + issued_after).to_s)
      signed_in["_started_at"].should eq(started_after.try { |second| (start.to_unix + second).to_s })

      renewed = cookie_after(signed_in)
      cookie_store(renewed, list, in_process.clock)["user_id"].should eq("7")
      cookie_store(copy, list, in_process.clock).empty?.should be_true
    end
  end

  it "keeps the ended session refused when a sign-out is the first to read the corrected clock" do
    in_process, list = list_that_dropped(signed_in_copy("ended", start), start, start + 2.hours)

    in_process.clock = start + 60.seconds
    list.revoke("signs out later", 60, in_process.clock, start.to_unix + 60)
    in_process.revoked_before.should eq(start.to_unix)
  end

  it "keeps the ended session refused when the request that dropped it read its session before the correction" do
    copy = signed_in_copy("ended", start)
    in_process, list = revoked_list(1, start)
    cookie_store(copy, list, start).destroy
    ahead = start + 2.hours
    signs_out = cookie_store(signed_in_copy("other", ahead), list, ahead)

    in_process.clock = start + 60.seconds
    signs_out.destroy
    in_process.size.should eq(1)
    cookie_store(copy, list, in_process.clock).empty?.should be_true
  end

  # One dropped entry has the latest end, second 100, and another one the
  # latest issue time, second 40.
  {
    "are dropped at once" => ->(list : RevokedSessionsWithSetClock) do
      list.revoke("ends last", 100, start, start.to_unix + 10)
      list.revoke("issued last", 50, start, start.to_unix + 40)
      list.revoke("later", 600, start + 100.seconds, start.to_unix + 100)
    end,
    "are dropped at once, listed the other way around" => ->(list : RevokedSessionsWithSetClock) do
      list.revoke("issued last", 50, start, start.to_unix + 40)
      list.revoke("ends last", 100, start, start.to_unix + 10)
      list.revoke("later", 600, start + 100.seconds, start.to_unix + 100)
    end,
    "are dropped one by one, the later end last" => ->(list : RevokedSessionsWithSetClock) do
      list.revoke("issued last", 50, start, start.to_unix + 40)
      list.revoke("ends last", 100, start, start.to_unix + 10)
      list.revoke("later", 600, start + 50.seconds, start.to_unix + 50)
      list.revoke("latest", 600, start + 100.seconds, start.to_unix + 100)
    end,
    "are dropped one by one, the later end first" => ->(list : RevokedSessionsWithSetClock) do
      2.times { |index| list.revoke("ends last #{index}", 100, start, start.to_unix + 10) }
      list.revoke("later", 600, start + 100.seconds, start.to_unix + 100)
      # This request read its session before the first two entries ended.
      list.revoke("issued last", 50, start, start.to_unix + 40)
      list.revoke("latest", 600, start + 100.seconds, start.to_unix + 100)
    end,
  }.each do |title, drop_two_entries|
    it "covers the latest issue time until the latest end when two entries #{title}" do
      list = RevokedSessionsWithSetClock.new(2, start + 200.seconds)
      drop_two_entries.call(list)
      list.revoked_before.should be_nil

      list.clock = start + 100.seconds
      list.revoked?("bystander", start.to_unix + 40, list.clock).should be_false
      list.clock = start + 99.seconds
      list.revoked?("bystander", start.to_unix + 40, list.clock).should be_true
      list.revoked?("bystander", start.to_unix + 41, list.clock).should be_false
      list.revoked_before.should eq(start.to_unix + 40)
    end
  end

  it "takes the end of an entry for an issue time that is not known" do
    list = RevokedSessionsWithSetClock.new(1, start + 60.seconds)
    list.revoke("ended", 60, start)
    list.revoke("later", 600, start + 60.seconds)

    list.clock = start + 59.seconds
    list.revoked?("ended", nil, list.clock).should be_true
    list.revoked?("ended", start.to_unix + 60, list.clock).should be_true
    list.revoked?("bystander", start.to_unix + 61, list.clock).should be_false
    list.session_start.should eq(Amber::Router::Session::SessionStart.new(issued_at: start.to_unix + 61, started_at: start.to_unix + 59))
  end

  it "keeps the later issue time of an id that is listed twice, in either order" do
    [[10, 20], [20, 10]].each do |issue_times|
      list = RevokedSessionsWithSetClock.new(1, start + 60.seconds)
      issue_times.each { |issued_after| list.revoke("ended", 60, start, start.to_unix + issued_after) }
      list.revoke("later", 600, start + 60.seconds, start.to_unix + 60)

      list.clock = start + 59.seconds
      list.revoked?("ended", start.to_unix + 20, list.clock).should be_true
      list.revoked_before.should eq(start.to_unix + 20)
    end
  end

  it "never moves the cut-off of an overflow backward" do
    list = RevokedSessionsWithSetClock.new(1, start + 30.seconds)
    2.times { |index| list.revoke("overflows #{index}", 600, start, start.to_unix) }
    list.revoke("ended", 60, start, start.to_unix + 10)
    list.clock = start + 60.seconds
    list.revoke("later", 600, start + 60.seconds, start.to_unix + 60)

    list.clock = start + 59.seconds
    list.revoked?("bystander", start.to_unix + 30, list.clock).should be_true
    list.revoked?("bystander", start.to_unix + 31, list.clock).should be_false
    list.revoked_before.should eq(start.to_unix + 30)
  end

  it "covers the dropped sessions once, so entries that end by the corrected clock refuse nobody" do
    list = RevokedSessionsWithSetClock.new(2, start + 2.hours)
    2.times { |index| list.revoke("ended #{index}", 3_600, start, start.to_unix) }
    list.revoke("ended while ahead", 3_600, start + 2.hours, start.to_unix)
    list.clock = start + 60.seconds
    list.revoked?("ended 0", start.to_unix, list.clock).should be_true

    # This entry leaves the full list by a clock that is right again.
    list.revoke("ends in time", 40, list.clock, start.to_unix + 50)
    list.clock = start + 100.seconds
    list.revoke("later", 60, list.clock, start.to_unix + 100)
    list.revoked?("bystander", start.to_unix + 50, list.clock).should be_false
    list.revoked_before.should eq(start.to_unix)
  end

  it "logs one warning that names the second of the cut-off" do
    in_process, list = list_that_dropped(signed_in_copy("ended", start), start, start + 2.hours)

    Log.capture("amber.router.session.revoked_sessions_in_process") do |logs|
      in_process.clock = start + 60.seconds
      2.times { list.revoked?("bystander", start.to_unix, in_process.clock) }
      logs.check(:warn, "The server's clock was corrected backward after the revoked session list dropped ended sessions, " \
                        "so every cookie session issued up to the latest of them (Unix second #{start.to_unix}) is refused.")
      logs.empty
    end
  end

  {
    "reads a session"  => ->(list : RevokedSessionsWithSetClock) { list.revoked?("bystander", start.to_unix, last_second); nil },
    "starts a session" => ->(list : RevokedSessionsWithSetClock) { list.session_start; nil },
    "ends a session"   => ->(list : RevokedSessionsWithSetClock) { list.revoke("ended", 60, last_second, start.to_unix); nil },
  }.each do |title, use_list|
    it "takes no correction from a fiber that #{title} while another one drops an entry a second later" do
      list = RevokedSessionsWithSetClock.new(1, last_second)
      list.revoke("ended", MAX_AGE + 1, start, start.to_unix)
      done = Channel(Nil).new(1)
      list.after_clock_read = -> do
        list.after_clock_read = -> { }
        spawn do
          list.clock = start + 2.hours
          list.revoke("later", 60, list.clock, list.clock.to_unix)
          done.send(nil)
        end
        Fiber.yield
      end
      use_list.call(list)
      select
      when done.receive
      when timeout(5.seconds)
        fail "the list did not read the clock"
      end

      list.revoked?("later", list.clock.to_unix, list.clock).should be_true
      list.revoked_before.should be_nil
    end
  end

  it "drops no entry one second before its end, so the full list refuses everyone instead" do
    in_process, list = revoked_list(1, last_second)
    list.revoke("ended", MAX_AGE + 1, start, start.to_unix)
    list.revoke("later", 60, last_second, last_second.to_unix)

    in_process.size.should eq(0)
    in_process.revoked_before.should eq(last_second.to_unix)
  end
end
