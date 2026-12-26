require "../../../spec_helper"
require "log/spec"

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
  getter list_of_expire_seconds = [] of Int32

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
    @list_of_expire_seconds << seconds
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

# Decision record 0085: a second listing writes the entry again, with less
# time to live when the session was issued ahead of this server's clock.
describe "an id that is listed twice in a shared adapter" do
  it "stays listed for a reader CLOCK_SKEW_SECONDS behind at the session's last second" do
    start = Time.unix(Time.utc.to_unix)
    adapter = ClockedSessionAdapter.new(start, reports_its_time: false)
    Amber::Adapters::AdapterFactory.register_session_adapter("clock_skew_listed_twice") { adapter.as(Amber::Adapters::SessionAdapter) }
    issued_at = start.to_unix + SKEW
    copy = Amber::Support::MessageVerifier.new(SECRET).generate(
      {"user_id" => "42", "id" => "twice", "_issued_at" => issued_at.to_s, "_signed_in" => "1"}.to_json, purpose: "ses")
    store = cookie_store(copy, "clock_skew_listed_twice", start)
    store.regenerate_id
    store.destroy

    list_of_seconds = adapter.list_of_expire_seconds
    list_of_seconds.size.should eq(3)
    list_of_seconds.min.should be < list_of_seconds.first
    last_second = Time.unix(issued_at + MAX_AGE)
    adapter.clock = last_second + SKEW.seconds
    cookie_store(copy, "clock_skew_listed_twice", last_second)["user_id"].should be_nil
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
  now = Time.unix(Time.utc.to_unix)
  # Each case: the store's clock, and the sign-out server's clock.
  {
    "at the cap: the sign-out server 2 * CLOCK_SKEW_SECONDS ahead of the store"           => {now, now + (2 * SKEW).seconds},
    "one step outside: the sign-out server 2 * CLOCK_SKEW_SECONDS + 1 ahead of the store" => {now, now + (2 * SKEW + 1).seconds},
    "far outside: the store reports the Unix epoch"                                       => {Time::UNIX_EPOCH, now},
    "far outside: the store reports a time before the year 1900"                          => {now - 4_000_000_000.seconds, now},
  }.each_with_index do |(case_name, clocks), index|
    it "keeps the entry for at most the padded life plus CLOCK_SKEW_SECONDS, #{case_name}" do
      store_now, sign_out_now = clocks
      adapter = ClockedSessionAdapter.new(store_now, reports_its_time: true)
      adapter_name = "clock_skew_store_behind_#{index}"
      Amber::Adapters::AdapterFactory.register_session_adapter(adapter_name) { adapter.as(Amber::Adapters::SessionAdapter) }
      signed_out_copy(adapter_name, sign_out_now)
      entry = "amber.revoked_session:skewed-#{adapter_name}"

      adapter.clock = store_now + (CAPPED_ENTRY_SECONDS - 1).seconds
      adapter.exists?(entry, "revoked").should be_true
      adapter.clock = store_now + CAPPED_ENTRY_SECONDS.seconds
      adapter.exists?(entry, "revoked").should be_false
    end
  end
end

# The time to live a shared list hands its adapter for *seconds*, with the
# store clock *store_clock_offset* from this server's, or no store clock.
private def shared_entry_seconds_for(seconds : Int32, store_clock_offset : Time::Span?, name : String) : Int32
  now = Time.unix(Time.utc.to_unix)
  store_now = store_clock_offset ? now + store_clock_offset : now
  adapter = ClockedSessionAdapter.new(store_now, reports_its_time: !store_clock_offset.nil?)
  Amber::Adapters::AdapterFactory.register_session_adapter(name) { adapter.as(Amber::Adapters::SessionAdapter) }
  Amber::Router::Session::RevokedSessionList.new(name).revoke("long-lived", seconds, now)
  adapter.list_of_expire_seconds.last
end

describe "a shared revocation entry for the longest remaining life" do
  largest_unpadded = Int32::MAX - 2 * SKEW

  {"with no store clock" => nil, "with a store clock equal to this server's" => 0.seconds}.each_with_index do |(case_name, offset), index|
    context case_name do
      it "is Int32::MAX at the boundary: a remaining life of Int32::MAX - 2 * CLOCK_SKEW_SECONDS" do
        shared_entry_seconds_for(largest_unpadded, offset, "int32_edge_#{index}").should eq(Int32::MAX)
      end

      it "stays Int32::MAX one step outside, and at a remaining life of Int32::MAX, without overflowing" do
        shared_entry_seconds_for(largest_unpadded + 1, offset, "int32_past_#{index}").should eq(Int32::MAX)
        shared_entry_seconds_for(Int32::MAX, offset, "int32_top_#{index}").should eq(Int32::MAX)
      end
    end
  end
end

describe "the warning about a store clock away from this server's" do
  {
    "at the boundary: the store CLOCK_SKEW_SECONDS ahead"       => {SKEW, false},
    "at the boundary: the store CLOCK_SKEW_SECONDS behind"      => {-SKEW, false},
    "one step outside: the store CLOCK_SKEW_SECONDS + 1 ahead"  => {SKEW + 1, true},
    "one step outside: the store CLOCK_SKEW_SECONDS + 1 behind" => {-(SKEW + 1), true},
  }.each_with_index do |(case_name, expectation), index|
    offset_seconds, warns = expectation
    it "#{warns ? "is" : "is not"} logged, #{case_name}" do
      Log.capture("amber.router.session.revoked_session_list") do |logs|
        shared_entry_seconds_for(LEFT, offset_seconds.seconds, "clock_warning_#{index}")
        if warns
          logs.next(:warn, "The session store's clock is #{offset_seconds} s from this server's; keep every server and the store within #{SKEW} s of each other.").empty
        else
          logs.empty
        end
      end
    end
  end
end

describe Amber::Adapters::SessionAdapter do
  it "reports no clock of its own by default, so a shared revocation is padded on both sides" do
    Amber::Adapters::MemorySessionAdapter.new.current_time.should be_nil
  end
end
