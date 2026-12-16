require "../../spec_helper"
require "../../../src/amber/testing"

# Compiles the `RedisQueueAdapter` example of docs/guides/background-jobs.md
# ("Writing a Custom Adapter") as written, against an in-memory stand-in for
# the Redis client, and runs Amber's dead-job check on it (#2196).
module GuideRedisQueueAdapterExample
  module Redis
    # The Redis commands the guide's example sends, kept in memory. `multi`
    # runs its block at once, which is what a transaction looks like to one
    # client.
    class Client
      @hashes = Hash(String, Hash(String, String)).new
      @lists = Hash(String, Deque(String)).new
      @sorted_sets = Hash(String, Hash(String, Float64)).new

      def multi(& : Client ->) : Nil
        yield self
      end

      def hset(key : String, field : String, value : String) : Int64
        bucket = (@hashes[key] ||= Hash(String, String).new)
        is_new = !bucket.has_key?(field)
        bucket[field] = value
        is_new ? 1_i64 : 0_i64
      end

      def hget(key : String, field : String) : String?
        @hashes[key]?.try(&.[field]?)
      end

      def hdel(key : String, field : String) : Int64
        @hashes[key]?.try(&.delete(field)) ? 1_i64 : 0_i64
      end

      def hexists(key : String, field : String) : Int64
        @hashes[key]?.try(&.has_key?(field)) ? 1_i64 : 0_i64
      end

      def hkeys(key : String) : Array(String)
        @hashes[key]?.try(&.keys) || [] of String
      end

      def hvals(key : String) : Array(String)
        @hashes[key]?.try(&.values) || [] of String
      end

      def lpush(key : String, value : String) : Int64
        list = (@lists[key] ||= Deque(String).new)
        list.unshift(value)
        list.size.to_i64
      end

      def rpop(key : String) : String?
        @lists[key]?.try(&.pop?)
      end

      # Removes every element equal to *value* (a *count* of 0, as the guide
      # sends).
      def lrem(key : String, count : Int32, value : String) : Int64
        list = @lists[key]?
        return 0_i64 unless list
        before = list.size
        list.reject! { |element| element == value }
        (before - list.size).to_i64
      end

      def llen(key : String) : Int64
        (@lists[key]?.try(&.size) || 0).to_i64
      end

      def del(key : String) : Int64
        deleted = @lists.delete(key) || @hashes.delete(key) || @sorted_sets.delete(key)
        deleted ? 1_i64 : 0_i64
      end

      def zadd(key : String, score : Float64, member : String) : Int64
        set = (@sorted_sets[key] ||= Hash(String, Float64).new)
        is_new = !set.has_key?(member)
        set[member] = score
        is_new ? 1_i64 : 0_i64
      end

      def zrem(key : String, member : String) : Int64
        @sorted_sets[key]?.try(&.delete(member)) ? 1_i64 : 0_i64
      end

      # Members scored from *min* ("-inf" or a number) to *max*, lowest first.
      def zrangebyscore(key : String, min : String, max : String) : Array(String)
        lowest = min == "-inf" ? -Float64::INFINITY : min.to_f
        highest = max.to_f
        set = @sorted_sets[key]?
        return [] of String unless set
        set.select { |_, score| lowest <= score <= highest }.to_a.sort_by!(&.[1]).map(&.[0])
      end
    end
  end

  {% begin %}
    {% guide = read_file("#{__DIR__.id}/../../../docs/guides/background-jobs.md") %}
    {% source = guide.split("\nclass RedisQueueAdapter")[1].split("\nend\n")[0] %}
    class RedisQueueAdapter{{ source.id }}
    end
  {% end %}
end

describe "The guide's RedisQueueAdapter example (#2196)" do
  describe ".check_dead_jobs_never_run" do
    it "passes Amber's dead-job check" do
      Amber::Testing::QueueAdapterContract.check_dead_jobs_never_run do
        GuideRedisQueueAdapterExample::RedisQueueAdapter.new(GuideRedisQueueAdapterExample::Redis::Client.new)
      end.should be_nil
    end

    context "at the boundary: a job recorded dead while its retry waits in the scheduled set" do
      it "dequeues nothing once the retry is due" do
        adapter = GuideRedisQueueAdapterExample::RedisQueueAdapter.new(GuideRedisQueueAdapterExample::Redis::Client.new)
        envelope = Amber::Jobs::JobEnvelope.new(job_class: "GuideJob", payload: "{}")
        adapter.enqueue(envelope)
        taken = adapter.dequeue("default") || raise "the job just enqueued was not dequeued"
        adapter.schedule(taken, Time.utc - 1.second)
        adapter.record_dead_job(taken, "boom")
        adapter.promote_due_jobs

        adapter.dequeue("default").should be_nil
        adapter.dead_jobs.map(&.id).should eq [taken.id]
      end
    end

    context "just past the boundary: the guide's adapter without its record_dead_job and mark_dead" do
      it "fails the check, naming the kept retry" do
        client = GuideRedisQueueAdapterExample::Redis::Client.new
        error = expect_raises(Spec::AssertionFailed) { Amber::Testing::QueueAdapterContract.check_dead_jobs_never_run { GuideRedisQueueAdapterWithoutDeadRecord.new(client) } }
        error.message.should eq "GuideRedisQueueAdapterWithoutDeadRecord: a job recorded dead while its due retry was still scheduled was dequeued again; a dead job must leave no stored copy"
      end
    end
  end
end

describe "The guide's RedisQueueAdapter#dequeue (#2216)" do
  it "returns the job enqueued" do
    adapter = GuideRedisQueueAdapterExample::RedisQueueAdapter.new(GuideRedisQueueAdapterExample::Redis::Client.new)
    envelope = Amber::Jobs::JobEnvelope.new(job_class: "GuideJob", payload: "{}")
    adapter.enqueue(envelope)

    adapter.dequeue("default").try(&.id).should eq envelope.id
    adapter.dequeue("default").should be_nil
  end

  context "at the boundary: a retry recorded dead between promote_due_jobs' ZREM and its LPUSH" do
    it "skips the id that reached the queue after the dead record" do
      client = GuideRedisQueueAdapterExample::Redis::Client.new
      adapter = GuideRedisQueueAdapterExample::RedisQueueAdapter.new(client)
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "GuideJob", payload: "{}")
      adapter.enqueue(envelope)
      taken = adapter.dequeue("default") || raise "the job just enqueued was not dequeued"
      adapter.schedule(taken, Time.utc - 1.second)
      client.zrem("scheduled", taken.id)
      adapter.record_dead_job(taken, "boom")
      client.lpush("queue:default", taken.id)

      adapter.dequeue("default").should be_nil
      adapter.dead_jobs.map(&.id).should eq [taken.id]
    end
  end

  context "just past the boundary: a dead job enqueued again" do
    it "runs it, and a dead id ahead of it in the queue is skipped" do
      client = GuideRedisQueueAdapterExample::Redis::Client.new
      adapter = GuideRedisQueueAdapterExample::RedisQueueAdapter.new(client)
      dead = Amber::Jobs::JobEnvelope.new(job_class: "DeadGuideJob", payload: "{}")
      adapter.enqueue(dead)
      adapter.mark_dead(dead.id, "boom")
      client.lpush("queue:default", dead.id)
      again = Amber::Jobs::JobEnvelope.new(job_class: "AgainGuideJob", payload: "{}")
      adapter.enqueue(again)
      adapter.mark_dead(again.id, "boom")
      adapter.enqueue(again)

      adapter.dequeue("default").try(&.id).should eq again.id
      adapter.dequeue("default").should be_nil
    end
  end
end

# The guide's adapter with the default `record_dead_job` and `mark_dead`
# (which records the job failed and leaves its id stored), as the example
# stood before #2196.
class GuideRedisQueueAdapterWithoutDeadRecord < GuideRedisQueueAdapterExample::RedisQueueAdapter
  def record_dead_job(envelope : Amber::Jobs::JobEnvelope, error : String) : Nil
    mark_failed(envelope.id, error)
  end

  def mark_dead(id : String, error : String) : Nil
    mark_failed(id, error)
  end
end
