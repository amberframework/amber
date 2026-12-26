require "../../spec_helper"

describe Amber::Adapters::MemorySessionAdapter do
  context "at the boundary: one session" do
    it "evicts the first session on the second insertion and preserves the new value" do
      adapter = Amber::Adapters::MemorySessionAdapter.new(max_sessions: 1)
      adapter.size.should eq 0
      adapter.set("first", "key", "one")
      adapter.size.should eq 1
      adapter.get("first", "key").should eq "one"
      adapter.set("first", "key", "updated")
      adapter.get("first", "key").should eq "updated"
      adapter.set("second", "key", "two")
      adapter.size.should eq 1
      adapter.get("first", "key").should be_nil
      adapter.get("second", "key").should eq "two"
    end
  end

  context "just past the boundary: zero sessions" do
    it "reports the exact capacity error" do
      failure = expect_raises(ArgumentError) { Amber::Adapters::MemorySessionAdapter.new(max_sessions: 0) }
      failure.message.should eq "max_sessions must be at least 1, got 0"
    end
  end

  describe "#size" do
    it "counts sessions as a UInt32, 0 when empty" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      typeof(adapter.size).should eq UInt32
      adapter.size.should eq 0_u32
      adapter.set("only", "key", "value")
      adapter.size.should eq 1_u32
    end

    context "at the boundary: as many sessions as max_sessions" do
      it "counts every one" do
        adapter = Amber::Adapters::MemorySessionAdapter.new(max_sessions: 3)
        {"a", "b", "c"}.each { |session_id| adapter.set(session_id, "key", session_id) }
        adapter.size.should eq 3_u32
      end
    end

    context "just past the boundary: one session more than max_sessions" do
      it "stays at max_sessions, since the oldest is evicted" do
        adapter = Amber::Adapters::MemorySessionAdapter.new(max_sessions: 3)
        {"a", "b", "c", "d"}.each { |session_id| adapter.set(session_id, "key", session_id) }
        adapter.size.should_not eq 4_u32
        adapter.size.should eq 3_u32
      end
    end
  end

  describe "#get and #set" do
    it "stores and retrieves values" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      session_id = "test_session_123"

      adapter.set(session_id, "key1", "value1")
      adapter.get(session_id, "key1").should eq("value1")
    end

    it "returns nil for non-existent keys" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      session_id = "test_session_123"

      adapter.get(session_id, "non_existent").should be_nil
    end

    it "returns nil for non-existent sessions" do
      adapter = Amber::Adapters::MemorySessionAdapter.new

      adapter.get("non_existent_session", "key1").should be_nil
    end

    it "updates existing values" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      session_id = "test_session_123"

      adapter.set(session_id, "key1", "value1")
      adapter.set(session_id, "key1", "updated_value")
      adapter.get(session_id, "key1").should eq("updated_value")
    end
  end

  describe "#exists?" do
    it "returns true for existing keys" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      session_id = "test_session_123"

      adapter.set(session_id, "key1", "value1")
      adapter.exists?(session_id, "key1").should be_true
    end

    it "returns false for non-existent keys" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      session_id = "test_session_123"

      adapter.exists?(session_id, "non_existent").should be_false
    end

    it "returns false for non-existent sessions" do
      adapter = Amber::Adapters::MemorySessionAdapter.new

      adapter.exists?("non_existent_session", "key1").should be_false
    end
  end

  describe "#delete" do
    it "removes specific keys" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      session_id = "test_session_123"

      adapter.set(session_id, "key1", "value1")
      adapter.set(session_id, "key2", "value2")

      adapter.delete(session_id, "key1")

      adapter.exists?(session_id, "key1").should be_false
      adapter.exists?(session_id, "key2").should be_true
    end

    it "handles deletion of non-existent keys gracefully" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      session_id = "test_session_123"

      adapter.delete(session_id, "non_existent")
      # Should not raise an error
    end
  end

  describe "#destroy" do
    it "removes entire sessions" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      session_id = "test_session_123"

      adapter.set(session_id, "key1", "value1")
      adapter.set(session_id, "key2", "value2")

      adapter.destroy(session_id)

      adapter.exists?(session_id, "key1").should be_false
      adapter.exists?(session_id, "key2").should be_false
      adapter.empty?(session_id).should be_true
    end
  end

  describe "#keys" do
    it "returns all keys for a session" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      session_id = "test_session_123"

      adapter.set(session_id, "key1", "value1")
      adapter.set(session_id, "key2", "value2")
      adapter.set(session_id, "key3", "value3")

      keys = adapter.keys(session_id)
      keys.should contain("key1")
      keys.should contain("key2")
      keys.should contain("key3")
      keys.size.should eq(3)
    end

    it "returns empty array for non-existent sessions" do
      adapter = Amber::Adapters::MemorySessionAdapter.new

      adapter.keys("non_existent_session").should be_empty
    end
  end

  describe "#values" do
    it "returns all values for a session" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      session_id = "test_session_123"

      adapter.set(session_id, "key1", "value1")
      adapter.set(session_id, "key2", "value2")
      adapter.set(session_id, "key3", "value3")

      values = adapter.values(session_id)
      values.should contain("value1")
      values.should contain("value2")
      values.should contain("value3")
      values.size.should eq(3)
    end

    it "returns empty array for non-existent sessions" do
      adapter = Amber::Adapters::MemorySessionAdapter.new

      adapter.values("non_existent_session").should be_empty
    end
  end

  describe "#to_hash" do
    it "returns session data as hash" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      session_id = "test_session_123"

      adapter.set(session_id, "key1", "value1")
      adapter.set(session_id, "key2", "value2")

      hash = adapter.to_hash(session_id)
      hash["key1"].should eq("value1")
      hash["key2"].should eq("value2")
      hash.size.should eq(2)
    end

    it "returns empty hash for non-existent sessions" do
      adapter = Amber::Adapters::MemorySessionAdapter.new

      adapter.to_hash("non_existent_session").should be_empty
    end
  end

  describe "#empty?" do
    it "returns true for sessions with no data" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      session_id = "test_session_123"

      adapter.empty?(session_id).should be_true
    end

    it "returns false for sessions with data" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      session_id = "test_session_123"

      adapter.set(session_id, "key1", "value1")
      adapter.empty?(session_id).should be_false
    end

    it "returns true after all keys are deleted" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      session_id = "test_session_123"

      adapter.set(session_id, "key1", "value1")
      adapter.delete(session_id, "key1")
      adapter.empty?(session_id).should be_true
    end
  end

  describe "#expire" do
    it "sets expiration for sessions" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      session_id = "test_session_123"

      adapter.set(session_id, "key1", "value1")
      adapter.expire(session_id, 1) # 1 second TTL

      # Should still be accessible immediately
      adapter.get(session_id, "key1").should eq("value1")

      # Wait for expiration
      sleep(1.1.seconds)

      # Should be expired now
      adapter.get(session_id, "key1").should be_nil
      adapter.exists?(session_id, "key1").should be_false
    end

    it "does not revive a session that has already expired when its TTL is reset" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      session_id = "expired_session"

      adapter.set(session_id, "user_id", "42")
      adapter.expire(session_id, 1) # 1 second TTL

      sleep(1.1.seconds) # the session is now expired but not yet cleaned up

      # `touch` resets the TTL through `expire`, with no read that would have
      # evicted the expired entry first. The session must stay gone.
      adapter.expire(session_id, 120)

      adapter.empty?(session_id).should be_true
      adapter.get(session_id, "user_id").should be_nil
    end

    it "handles expiration of non-existent sessions gracefully" do
      adapter = Amber::Adapters::MemorySessionAdapter.new

      adapter.expire("non_existent_session", 1)
      # Should not raise an error
    end
  end

  describe "#batch_set" do
    it "sets multiple key-value pairs atomically" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      session_id = "test_session_123"

      data = {"key1" => "value1", "key2" => "value2", "key3" => "value3"}
      adapter.batch_set(session_id, data)

      adapter.get(session_id, "key1").should eq("value1")
      adapter.get(session_id, "key2").should eq("value2")
      adapter.get(session_id, "key3").should eq("value3")
    end
  end

  describe "#batch" do
    it "performs multiple operations atomically" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      session_id = "test_session_123"

      adapter.batch(session_id) do |operations|
        operations.set("key1", "value1")
        operations.set("key2", "value2")
        operations.expire(60)
      end

      adapter.get(session_id, "key1").should eq("value1")
      adapter.get(session_id, "key2").should eq("value2")
    end
  end

  # Clients that never send their session cookie back start a new session on
  # every request; the limit keeps them from growing the process.
  describe "size limit" do
    it "defaults to 10,000 sessions" do
      Amber::Adapters::MemorySessionAdapter.new.max_sessions.should eq 10_000
    end

    it "never holds more sessions than its limit" do
      adapter = Amber::Adapters::MemorySessionAdapter.new(max_sessions: 3)

      10.times { |number| adapter.set("session_#{number}", "_flash", "{}") }

      adapter.size.should eq 3
    end

    it "drops the session used longest ago first" do
      adapter = Amber::Adapters::MemorySessionAdapter.new(max_sessions: 3)
      adapter.set("first", "key", "1")
      adapter.set("second", "key", "2")
      adapter.set("third", "key", "3")

      adapter.get("first", "key")
      adapter.set("fourth", "key", "4")

      adapter.get("first", "key").should eq "1"
      adapter.get("second", "key").should be_nil
      adapter.get("third", "key").should eq "3"
      adapter.get("fourth", "key").should eq "4"
    end

    it "keeps updating an existing session at the limit without dropping another" do
      adapter = Amber::Adapters::MemorySessionAdapter.new(max_sessions: 2)
      adapter.set("first", "key", "1")
      adapter.set("second", "key", "2")

      adapter.set("first", "other", "x")
      adapter.batch_set("second", {"other" => "y"})
      adapter.expire("first", 60)

      adapter.size.should eq 2
      adapter.get("first", "other").should eq "x"
      adapter.get("second", "other").should eq "y"
    end

    it "counts batch_set sessions toward the limit" do
      adapter = Amber::Adapters::MemorySessionAdapter.new(max_sessions: 2)

      5.times { |number| adapter.batch_set("session_#{number}", {"key" => "value"}) }

      adapter.size.should eq 2
    end

    it "rejects a limit below 1" do
      expect_raises(ArgumentError, /max_sessions/) do
        Amber::Adapters::MemorySessionAdapter.new(max_sessions: 0)
      end
    end
  end
end

# Type-checks spec/fixtures/compile/memory_session_adapter_past_int32_limit.cr
# in a child process, so its intended compile error fails only this example.
private def type_check_limit_past_int32 : {Process::Status, String}
  fixture_path = File.expand_path("../../fixtures/compile/memory_session_adapter_past_int32_limit.cr", __DIR__)
  compiler_output = IO::Memory.new
  status = Process.run(FixtureCompiler.executable, ["build", "--no-codegen", "--no-color", fixture_path], output: compiler_output, error: compiler_output)
  {status, compiler_output.to_s}
end

describe "the largest max_sessions" do
  context "at the boundary: Int32::MAX sessions" do
    it "is accepted, and a session is stored under it" do
      adapter = Amber::Adapters::MemorySessionAdapter.new(max_sessions: Int32::MAX)
      adapter.max_sessions.should eq 2_147_483_647
      adapter.set("first", "key", "1")
      adapter.set("second", "key", "2")
      adapter.size.should eq 2
      adapter.get("first", "key").should eq "1"
    end
  end

  context "just past the boundary: Int32::MAX + 1 sessions" do
    it "does not compile" do
      status, compiler_output = type_check_limit_past_int32
      status.success?.should be_false
      compiler_output.should contain "Error: expected argument 'max_sessions' to 'Amber::Adapters::MemorySessionAdapter.new' to be Int32, not Int64"
    end
  end
end
