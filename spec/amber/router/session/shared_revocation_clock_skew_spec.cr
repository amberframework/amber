require "../../../spec_helper"

# A sign-out kept in a shared adapter is read by servers whose clocks differ
# from the sign-out server's by up to CLOCK_SKEW_SECONDS, so the entry lasts
# to the session's latest end on any of them.
private SECRET  = "s" * 64
private MAX_AGE = 3_600
private SKEW    = Amber::Configuration::SessionConfig::CLOCK_SKEW_SECONDS
private LEFT    = 100

# A shared store with a clock the spec moves: entries end by `clock`, and
# `current_time` reports it only when *reports_its_time* is set.
private class ClockedSessionAdapter < Amber::Adapters::SessionAdapter
  property clock : Time

  @data_of_session = {} of String => Hash(String, String)
  @expiry_of_session = {} of String => Time

  def initialize(@clock : Time, @reports_its_time : Bool)
  end

  def current_time : Time?
    @clock if @reports_its_time
  end

  def get(session_id : String, key : String) : String?
    live_data(session_id).try &.[key]?
  end

  def set(session_id : String, key : String, value : String) : Nil
    (@data_of_session[session_id] ||= {} of String => String)[key] = value
  end

  def delete(session_id : String, key : String) : Nil
    @data_of_session[session_id]?.try &.delete(key)
  end

  def destroy(session_id : String) : Nil
    @data_of_session.delete(session_id)
    @expiry_of_session.delete(session_id)
  end

  def exists?(session_id : String, key : String) : Bool
    live_entry = live_data(session_id)
    !live_entry.nil? && live_entry.has_key?(key)
  end

  def keys(session_id : String) : Array(String)
    live_data(session_id).try(&.keys) || [] of String
  end

  def values(session_id : String) : Array(String)
    live_data(session_id).try(&.values) || [] of String
  end

  def to_hash(session_id : String) : Hash(String, String)
    live_data(session_id).try(&.dup) || {} of String => String
  end

  def empty?(session_id : String) : Bool
    keys(session_id).empty?
  end

  def expire(session_id : String, seconds : Int32) : Nil
    @expiry_of_session[session_id] = @clock + seconds.seconds
  end

  def batch_set(session_id : String, hash : Hash(String, String)) : Nil
    hash.each { |key, value| set(session_id, key, value) }
  end

  def batch(session_id : String, & : Amber::Adapters::SessionBatchOperations ->) : Nil
    yield ClockedBatch.new(self, session_id)
  end

  private def live_data(session_id : String) : Hash(String, String)?
    expiry = @expiry_of_session[session_id]?
    return nil if expiry && @clock >= expiry
    @data_of_session[session_id]?
  end
end

private class ClockedBatch < Amber::Adapters::SessionBatchOperations
  def initialize(@adapter : ClockedSessionAdapter, @session_id : String)
  end

  def set(key : String, value : String) : Nil
    @adapter.set(@session_id, key, value)
  end

  def delete(key : String) : Nil
    @adapter.delete(@session_id, key)
  end

  def expire(seconds : Int32) : Nil
    @adapter.expire(@session_id, seconds)
  end
end

private def cookie_store(value : String, adapter_name : String, now : Time) : Amber::Router::Session::CookieStore
  jar = Amber::Router::Cookies::Store.new(nil, SECRET)
  jar.update({"ses" => HTTP::Cookie.new("ses", value)})
  Amber::Router::Session::CookieStore.new(jar.signed, "ses", 0, max_age_seconds: MAX_AGE,
    revoked_sessions: Amber::Router::Session::RevokedSessionList.new(adapter_name), now: now)
end

# Signs out, on a server whose clock reads *sign_out_now*, a session with
# LEFT seconds of life by that clock, and returns its cookie and its last
# second (the moment a reader's clock still reads it).
private def signed_out_copy(adapter_name : String, sign_out_now : Time) : {String, Time}
  issued_at = sign_out_now.to_unix - MAX_AGE + LEFT
  copy = Amber::Support::MessageVerifier.new(SECRET).generate(
    {"user_id" => "42", "id" => "skewed-#{adapter_name}", "_issued_at" => issued_at.to_s, "_signed_in" => "1"}.to_json,
    purpose: "ses")
  cookie_store(copy, adapter_name, sign_out_now).destroy
  {copy, Time.unix(issued_at + MAX_AGE)}
end

describe "a sign-out kept in a shared adapter with no clock of its own" do
  start = Time.unix(Time.utc.to_unix)
  adapter = ClockedSessionAdapter.new(start, reports_its_time: false)
  Amber::Adapters::AdapterFactory.register_session_adapter("clock_skew_padded") { adapter.as(Amber::Adapters::SessionAdapter) }
  copy, last_second = signed_out_copy("clock_skew_padded", start)

  context "at the boundary: a reader CLOCK_SKEW_SECONDS behind, at the session's last second" do
    it "finds the revocation" do
      adapter.clock = last_second + SKEW.seconds
      cookie_store(copy, "clock_skew_padded", last_second)["user_id"].should be_nil
    end
  end

  context "one step outside: a reader CLOCK_SKEW_SECONDS + 1 behind, at the session's last second" do
    it "still finds the revocation, which the padding covers" do
      adapter.clock = last_second + (SKEW + 1).seconds
      cookie_store(copy, "clock_skew_padded", last_second)["user_id"].should be_nil
    end
  end

  it "keeps the entry for the session's remaining life plus CLOCK_SKEW_SECONDS on both sides, then drops it" do
    adapter.clock = start + (LEFT + 2 * SKEW).seconds
    adapter.exists?("amber.revoked_session:skewed-clock_skew_padded", "revoked").should be_true
    adapter.clock = start + (LEFT + 1 + 2 * SKEW).seconds
    adapter.exists?("amber.revoked_session:skewed-clock_skew_padded", "revoked").should be_false
  end
end

describe "a sign-out kept in a shared adapter whose store clock runs ahead of every server" do
  store_now = Time.unix(Time.utc.to_unix)
  adapter = ClockedSessionAdapter.new(store_now, reports_its_time: true)
  Amber::Adapters::AdapterFactory.register_session_adapter("clock_skew_store_ahead") { adapter.as(Amber::Adapters::SessionAdapter) }
  # Every server reads 400 s behind the store, more than CLOCK_SKEW_SECONDS.
  copy, last_second = signed_out_copy("clock_skew_store_ahead", store_now - 400.seconds)

  it "still finds the revocation at the session's last second, since a store clock never shortens the entry" do
    adapter.clock = last_second + 400.seconds
    cookie_store(copy, "clock_skew_store_ahead", last_second)["user_id"].should be_nil
  end
end

describe "a sign-out kept in a shared adapter, from a server 2 * CLOCK_SKEW_SECONDS ahead of the store" do
  store_now = Time.unix(Time.utc.to_unix)
  adapter = ClockedSessionAdapter.new(store_now, reports_its_time: true)
  Amber::Adapters::AdapterFactory.register_session_adapter("clock_skew_store_lengthens") { adapter.as(Amber::Adapters::SessionAdapter) }
  copy, last_second = signed_out_copy("clock_skew_store_lengthens", store_now + (2 * SKEW).seconds)

  context "at the boundary: a reader CLOCK_SKEW_SECONDS behind the store, at the session's last second" do
    it "finds the revocation, which the store's clock kept past the padding" do
      adapter.clock = store_now + (LEFT + 3 * SKEW).seconds
      cookie_store(copy, "clock_skew_store_lengthens", last_second)["user_id"].should be_nil
    end
  end

  context "one step outside: one second after that, by the store's clock" do
    it "has dropped the entry, since no reader within CLOCK_SKEW_SECONDS of the store reads the session then" do
      adapter.clock = store_now + (LEFT + 3 * SKEW + 1).seconds
      adapter.exists?("amber.revoked_session:skewed-clock_skew_store_lengthens", "revoked").should be_false
    end
  end
end

# The longest a store clock may keep an entry: the padded life plus one more
# CLOCK_SKEW_SECONDS, counted from the sign-out by the store's clock.
private CAPPED_ENTRY_SECONDS = LEFT + 1 + 3 * SKEW

describe "a sign-out kept in a shared adapter whose store clock runs far behind" do
  {
    "at the cap: the sign-out server 2 * CLOCK_SKEW_SECONDS ahead of the store"                  => (2 * SKEW).seconds,
    "one step outside: the sign-out server 2 * CLOCK_SKEW_SECONDS + 1 ahead of the store"        => (2 * SKEW + 1).seconds,
    "far outside: the store reports the Unix epoch while the sign-out server reads the time now" => Time.utc - Time::UNIX_EPOCH,
    "far outside: the store reports a time before the year 1900"                                 => 4_000_000_000.seconds,
  }.each_with_index do |(case_name, sign_out_server_lead), index|
    it "keeps the entry for at most the padded life plus CLOCK_SKEW_SECONDS, #{case_name}" do
      store_now = case_name.starts_with?("far") ? Time.unix(Time.utc.to_unix) - sign_out_server_lead : Time.unix(Time.utc.to_unix)
      adapter = ClockedSessionAdapter.new(store_now, reports_its_time: true)
      adapter_name = "clock_skew_store_behind_#{index}"
      Amber::Adapters::AdapterFactory.register_session_adapter(adapter_name) { adapter.as(Amber::Adapters::SessionAdapter) }
      signed_out_copy(adapter_name, Time.unix((store_now + sign_out_server_lead).to_unix))
      entry = "amber.revoked_session:skewed-#{adapter_name}"

      adapter.clock = store_now + (CAPPED_ENTRY_SECONDS - 1).seconds
      adapter.exists?(entry, "revoked").should be_true
      adapter.clock = store_now + CAPPED_ENTRY_SECONDS.seconds
      adapter.exists?(entry, "revoked").should be_false
    end
  end
end

describe Amber::Adapters::SessionAdapter do
  it "reports no clock of its own by default, so a shared revocation is padded on both sides" do
    Amber::Adapters::MemorySessionAdapter.new.current_time.should be_nil
  end
end
