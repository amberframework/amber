require "../../spec_helper"
require "../../../src/amber/testing"

# Compiles the `RedisQueueAdapter` example of docs/guides/background-jobs.md
# ("Writing a Custom Adapter") as written, against an in-memory stand-in for
# the Redis client, and runs Amber's dead-job check on it (#2196).
module GuideRedisQueueAdapterExample
  # A stand-in for the jgaskins/redis shard (0.16.0) with the shape the
  # guide relies on: `Client` sends single commands and offers WATCH only in
  # its block form, which yields a `Connection`; the watched reads, `unwatch`
  # and `multi` exist only on that `Connection`. A guide that sends a watched
  # GET or ZRANGE, `unwatch` or its MULTI through the client's pool does not
  # compile here, as its WATCH would not guard anything there. Commands the
  # guide also sends unwatched (`hget`, `hset`, `hdel`, `hgetall`, `rpop`,
  # `llen`, `del`) stay on the client, as on the real one, so a watched
  # `hget` sent through the client would still compile.
  module Redis
    alias Value = String | Int64 | Nil | Array(Value)

    # A lost connection, as `DB::PoolResourceLost` is for the pool.
    class ResourceLost < Exception
    end

    # The pool gave up, as `DB::PoolRetryAttemptsExceeded` does.
    class PoolRetryAttemptsExceeded < Exception
    end

    # The data, kept in memory, and the count of writes to each key that
    # WATCH compares. Specs use it directly as other clients and to read
    # what is stored.
    class Store
      @hashes = Hash(String, Hash(String, String)).new
      @lists = Hash(String, Deque(String)).new
      @sorted_sets = Hash(String, Hash(String, Float64)).new
      @string_values = Hash(String, String).new
      @write_count_by_key = Hash(String, UInt64).new(0_u64)
      # Set while another client's commands run, so their own MULTIs take
      # no turn from `list_of_other_clients`.
      @running_other_client = false

      # Other clients' commands, one taken at the start of each MULTI (not
      # one an other client runs), as writes landing between a read and
      # EXEC.
      getter list_of_other_clients = Deque(Proc(Nil)).new

      # How many UNWATCHes still to come lose their connection, as a dead
      # socket does once jgaskins/redis's reconnects run out.
      property unwatches_to_lose : UInt8 = 0_u8

      # How many watched GETs still to come lose their connection, before
      # the block reaches its MULTI.
      property reads_to_lose : UInt8 = 0_u8

      # How many EXECs still to come write and then lose their reply, as a
      # dead socket does after the server ran EXEC.
      property exec_replies_to_lose : UInt8 = 0_u8

      # How many MULTIs reached EXEC and wrote.
      getter exec_count : UInt32 = 0_u32

      def count_exec : Nil
        @exec_count += 1_u32
      end

      def write_count(key : String) : UInt64
        @write_count_by_key[key]
      end

      # Runs the next other client's commands, if one waits.
      def run_next_other_client : Nil
        return if @running_other_client
        other_client = @list_of_other_clients.shift?
        return unless other_client
        @running_other_client = true
        begin
          other_client.call
        ensure
          @running_other_client = false
        end
      end

      def get(key : String) : String?
        @string_values[key]?
      end

      def set(key : String, value : String) : String
        @string_values[key] = value
        written(key)
        "OK"
      end

      def hset(key : String, field : String, value : String) : Int64
        bucket = (@hashes[key] ||= Hash(String, String).new)
        is_new = !bucket.has_key?(field)
        bucket[field] = value
        written(key)
        is_new ? 1_i64 : 0_i64
      end

      def hget(key : String, field : String) : String?
        @hashes[key]?.try(&.[field]?)
      end

      def hdel(key : String, field : String) : Int64
        return 0_i64 unless @hashes[key]?.try(&.delete(field))
        written(key)
        1_i64
      end

      # HGETALL's reply: field, value, field, value.
      def hgetall(key : String) : Array(Value)
        list_of_replies = [] of Value
        @hashes[key]?.try(&.each { |field, value| list_of_replies << field << value })
        list_of_replies
      end

      def lpush(key : String, value : String) : Int64
        list = (@lists[key] ||= Deque(String).new)
        list.unshift(value)
        written(key)
        list.size.to_i64
      end

      def rpop(key : String) : String?
        popped = @lists[key]?.try(&.pop?)
        written(key) if popped
        popped
      end

      # Removes every element equal to *value* (a *count* of 0, as the guide
      # sends).
      def lrem(key : String, count : Int32, value : String) : Int64
        list = @lists[key]?
        return 0_i64 unless list
        before = list.size
        list.reject! { |element| element == value }
        written(key) if list.size < before
        (before - list.size).to_i64
      end

      def llen(key : String) : Int64
        (@lists[key]?.try(&.size) || 0).to_i64
      end

      def del(key : String) : Int64
        deleted = @lists.delete(key) || @hashes.delete(key) || @sorted_sets.delete(key) || @string_values.delete(key)
        written(key) if deleted
        deleted ? 1_i64 : 0_i64
      end

      # Signals a WATCH only when the member is new or its score changes, as
      # Redis does.
      def zadd(key : String, score : Float64, member : String) : Int64
        set = (@sorted_sets[key] ||= Hash(String, Float64).new)
        earlier_score = set[member]?
        set[member] = score
        written(key) unless earlier_score == score
        earlier_score ? 0_i64 : 1_i64
      end

      def zrem(key : String, member : String) : Int64
        return 0_i64 unless @sorted_sets[key]?.try(&.delete(member))
        written(key)
        1_i64
      end

      # Members scored from *start* ("-inf" or a number) to *stop*, lowest
      # first (ZRANGE BYSCORE).
      def zrange_by_score(key : String, start : String, stop : String) : Array(Value)
        lowest = start == "-inf" ? -Float64::INFINITY : start.to_f
        highest = stop.to_f
        set = @sorted_sets[key]?
        return [] of Value unless set
        set.select { |_, score| lowest <= score <= highest }.to_a.sort_by!(&.[1]).map { |(member, _)| member.as(Value) }
      end

      private def written(key : String) : Nil
        @write_count_by_key[key] += 1_u64
      end
    end

    # The client: single commands, each on a pooled connection in the real
    # shard, and `watch` in its block form only.
    class Client
      getter store = Store.new
      # A pool of one: every `watch` checks out this connection, so a WATCH
      # a block leaves on it is still there for the next user, as in the
      # real pool. Specs read what it still watches.
      getter(connection : Connection) { Connection.new(@store) }

      # How many times `watch` runs its whole block, as crystal-db's
      # `Pool#retry` does when the connection is lost (`ResourceLost`); the
      # real count depends on the pool's idle connections and
      # `retry_attempts`.
      WATCH_ATTEMPTS = 3_u8

      def watch(*keys : String, & : Connection -> T) : T forall T
        WATCH_ATTEMPTS.times do
          begin
            keys.each { |key| connection.watch(key) }
            return yield connection
          rescue ResourceLost
            @connection = Connection.new(@store)
          end
        end
        raise PoolRetryAttemptsExceeded.new("the pool lost a connection on each of #{WATCH_ATTEMPTS} attempts")
      end

      def hset(key : String, field : String, value : String) : Int64
        @store.hset(key, field, value)
      end

      def hget(key : String, field : String) : String?
        @store.hget(key, field)
      end

      def hdel(key : String, field : String) : Int64
        @store.hdel(key, field)
      end

      def hgetall(key : String) : Array(Value)
        @store.hgetall(key)
      end

      def rpop(key : String) : String?
        @store.rpop(key)
      end

      def llen(key : String) : Int64
        @store.llen(key)
      end

      def del(key : String) : Int64
        @store.del(key)
      end
    end

    # The connection `Client#watch` yields: the WATCH it holds, the reads
    # made under it, and its MULTI, which does not run (and returns nil, as
    # EXEC does) when a watched key was written since it was watched.
    class Connection
      @watched_write_count_by_key = Hash(String, UInt64).new

      def initialize(@store : Store)
      end

      def watch(key : String) : String
        @watched_write_count_by_key[key] = @store.write_count(key)
        "OK"
      end

      def unwatch : String
        if @store.unwatches_to_lose > 0
          @store.unwatches_to_lose -= 1
          raise ResourceLost.new("the connection was lost at UNWATCH")
        end
        @watched_write_count_by_key.clear
        "OK"
      end

      def watched_keys : Array(String)
        @watched_write_count_by_key.keys
      end

      def get(key : String) : String?
        if @store.reads_to_lose > 0
          @store.reads_to_lose -= 1
          raise ResourceLost.new("the connection was lost at GET")
        end
        @store.get(key)
      end

      def hget(key : String, field : String) : String?
        @store.hget(key, field)
      end

      def zrange(key : String, start : String, stop : String, by order : Symbol) : Array(Value)
        raise ArgumentError.new("the stand-in reads ZRANGE BYSCORE only, got #{order}") unless order == :score
        @store.zrange_by_score(key, start, stop)
      end

      def multi(& : Transaction ->) : Array(Value)?
        watched = @watched_write_count_by_key.dup
        @watched_write_count_by_key.clear
        @store.run_next_other_client
        return nil if watched.any? { |key, count| @store.write_count(key) != count }
        yield Transaction.new(@store)
        @store.count_exec
        if @store.exec_replies_to_lose > 0
          @store.exec_replies_to_lose -= 1
          raise ResourceLost.new("the connection was lost before the EXEC reply")
        end
        [] of Value
      end
    end

    # The commands queued inside MULTI, applied at once at EXEC.
    class Transaction
      def initialize(@store : Store)
      end

      def set(key : String, value : String) : Nil
        @store.set(key, value)
      end

      def hset(key : String, field : String, value : String) : Nil
        @store.hset(key, field, value)
      end

      def hdel(key : String, field : String) : Nil
        @store.hdel(key, field)
      end

      def lpush(key : String, value : String) : Nil
        @store.lpush(key, value)
      end

      def lrem(key : String, count : Int32, value : String) : Nil
        @store.lrem(key, count, value)
      end

      def zadd(key : String, score : Float64, member : String) : Nil
        @store.zadd(key, score, member)
      end

      def zrem(key : String, member : String) : Nil
        @store.zrem(key, member)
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

# Every id the guide adapter's `dequeue` returns from "default" until it
# returns nil.
private def drained_ids(adapter : GuideRedisQueueAdapterExample::RedisQueueAdapter) : Array(String)
  list_of_ids = [] of String
  while envelope = adapter.dequeue("default")
    list_of_ids << envelope.id
  end
  list_of_ids
end

# A job taken, its retry recorded dead between promote_due_jobs' ZREM and its
# LPUSH, so its id sits in the queue list after the dead record.
private def guide_adapter_with_stale_dead_id : {GuideRedisQueueAdapterExample::Redis::Client, GuideRedisQueueAdapterExample::RedisQueueAdapter, Amber::Jobs::JobEnvelope}
  client = GuideRedisQueueAdapterExample::Redis::Client.new
  adapter = GuideRedisQueueAdapterExample::RedisQueueAdapter.new(client)
  adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "GuideJob", payload: "{}"))
  taken = adapter.dequeue("default") || raise "the job just enqueued was not dequeued"
  adapter.schedule(taken, Time.utc - 1.second)
  client.store.zrem("scheduled", taken.id)
  adapter.record_dead_job(taken, "boom")
  client.store.lpush("queue:default", taken.id)
  {client, adapter, taken}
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
      client.store.zrem("scheduled", taken.id)
      adapter.record_dead_job(taken, "boom")
      client.store.lpush("queue:default", taken.id)

      adapter.dequeue("default").should be_nil
      adapter.dead_jobs.map(&.id).should eq [taken.id]
    end
  end

  context "at the boundary: that dead job requeued while its stale id is still listed" do
    it "hands it out once when requeued with enqueue" do
      _client, adapter, taken = guide_adapter_with_stale_dead_id
      adapter.enqueue(taken)

      drained_ids(adapter).should eq [taken.id]
    end

    it "hands out a scheduled job enqueued again once, after its time has come" do
      client = GuideRedisQueueAdapterExample::Redis::Client.new
      adapter = GuideRedisQueueAdapterExample::RedisQueueAdapter.new(client)
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "GuideJob", payload: "{}")
      adapter.schedule(envelope, Time.utc - 1.second)
      adapter.enqueue(envelope)
      adapter.promote_due_jobs

      drained_ids(adapter).should eq [envelope.id]
    end

    it "hands it out once when requeued with schedule and promoted" do
      _client, adapter, taken = guide_adapter_with_stale_dead_id
      adapter.schedule(taken, Time.utc - 1.second)
      adapter.promote_due_jobs

      drained_ids(adapter).should eq [taken.id]
    end
  end

  context "just past the boundary: a dead job enqueued again" do
    it "runs it, and a dead id ahead of it in the queue is skipped" do
      client = GuideRedisQueueAdapterExample::Redis::Client.new
      adapter = GuideRedisQueueAdapterExample::RedisQueueAdapter.new(client)
      dead = Amber::Jobs::JobEnvelope.new(job_class: "DeadGuideJob", payload: "{}")
      adapter.enqueue(dead)
      adapter.mark_dead(dead.id, "boom")
      client.store.lpush("queue:default", dead.id)
      again = Amber::Jobs::JobEnvelope.new(job_class: "AgainGuideJob", payload: "{}")
      adapter.enqueue(again)
      adapter.mark_dead(again.id, "boom")
      adapter.enqueue(again)

      adapter.dequeue("default").try(&.id).should eq again.id
      adapter.dequeue("default").should be_nil
    end
  end
end

# The ids the stand-in client holds in the guide adapter's scheduled set.
private def scheduled_ids(client : GuideRedisQueueAdapterExample::Redis::Client) : Array(String)
  client.store.zrange_by_score("scheduled", "-inf", Float64::MAX.to_s).map(&.as(String))
end

# The guide's adapter on a fresh stand-in client, with one job enqueued and
# taken, as a worker holds it before it schedules a retry.
private def guide_adapter_with_taken_job : {GuideRedisQueueAdapterExample::Redis::Client, GuideRedisQueueAdapterExample::RedisQueueAdapter, Amber::Jobs::JobEnvelope}
  client = GuideRedisQueueAdapterExample::Redis::Client.new
  adapter = GuideRedisQueueAdapterExample::RedisQueueAdapter.new(client)
  adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "GuideJob", payload: "{}"))
  taken = adapter.dequeue("default") || raise "the job just enqueued was not dequeued"
  {client, adapter, taken}
end

# The dequeue skip would hide a dead id left in a list or the set, so these
# read the store itself.
describe "The guide's RedisQueueAdapter dead records leave no id stored (#2216)" do
  describe "#record_dead_job" do
    it "removes a retry's id from the scheduled set" do
      client, adapter, taken = guide_adapter_with_taken_job
      adapter.schedule(taken, 1.hour.from_now)
      adapter.record_dead_job(taken, "boom")

      scheduled_ids(client).should be_empty
    end

    context "at the boundary: the retry already promoted into its queue" do
      it "removes its id from the queue list" do
        client, adapter, taken = guide_adapter_with_taken_job
        adapter.schedule(taken, Time.utc - 1.second)
        adapter.promote_due_jobs
        client.llen("queue:default").should eq 1
        adapter.record_dead_job(taken, "boom")

        client.llen("queue:default").should eq 0
      end
    end

    context "just past the boundary: another job waiting in the same queue" do
      it "leaves that job's id, which dequeue then reads (its stored body is not JSON here)" do
        client, adapter, taken = guide_adapter_with_taken_job
        other = Amber::Jobs::JobEnvelope.new(job_class: "OtherGuideJob", payload: "{}")
        adapter.enqueue(other)
        client.hset("jobs", other.id, "not json")
        adapter.record_dead_job(taken, "boom")

        client.llen("queue:default").should eq 1
        error = expect_raises(JSON::ParseException) { adapter.dequeue("default") }
        error.message.should eq "Unexpected char 'o' at line 1, column 2"
      end
    end
  end

  describe "#mark_dead" do
    it "removes a queued job's id from its queue list" do
      client = GuideRedisQueueAdapterExample::Redis::Client.new
      adapter = GuideRedisQueueAdapterExample::RedisQueueAdapter.new(client)
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "GuideJob", payload: "{}")
      adapter.enqueue(envelope)
      adapter.mark_dead(envelope.id, "boom")

      client.llen("queue:default").should eq 0
    end

    context "at the boundary: a retry still in the scheduled set" do
      it "removes its id from the scheduled set" do
        client, adapter, taken = guide_adapter_with_taken_job
        adapter.schedule(taken, 1.hour.from_now)
        adapter.mark_dead(taken.id, "boom")

        scheduled_ids(client).should be_empty
      end
    end

    context "just past the boundary: an id the adapter never stored, or a job whose body is not JSON" do
      it "leaves the scheduled retry of another job" do
        client, adapter, taken = guide_adapter_with_taken_job
        adapter.schedule(taken, 1.hour.from_now)
        adapter.mark_dead("no-such-id", "boom")

        scheduled_ids(client).should eq [taken.id]
      end

      it "raises before its transaction for a job with no job_queue key and a body that is not JSON, so it stays queued and is not recorded dead" do
        client = GuideRedisQueueAdapterExample::Redis::Client.new
        adapter = GuideRedisQueueAdapterExample::RedisQueueAdapter.new(client)
        envelope = Amber::Jobs::JobEnvelope.new(job_class: "GuideJob", payload: "{}")
        adapter.enqueue(envelope)
        client.store.del("job_queue:#{envelope.id}")
        client.hset("jobs", envelope.id, "not json")
        error = expect_raises(JSON::ParseException) { adapter.mark_dead(envelope.id, "boom") }
        error.message.should eq "Unexpected char 'o' at line 1, column 2"

        client.llen("queue:default").should eq 1
        client.hgetall("dead").should be_empty
      end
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

# A job stored under "default" and never taken.
private def guide_adapter_with_queued_job : {GuideRedisQueueAdapterExample::Redis::Client, GuideRedisQueueAdapterExample::RedisQueueAdapter, Amber::Jobs::JobEnvelope}
  client = GuideRedisQueueAdapterExample::Redis::Client.new
  adapter = GuideRedisQueueAdapterExample::RedisQueueAdapter.new(client)
  envelope = Amber::Jobs::JobEnvelope.new(job_class: "GuideJob", payload: "{}")
  adapter.enqueue(envelope)
  {client, adapter, envelope}
end

# Every id the guide adapter's `dequeue` returns from *queue* until it
# returns nil.
private def drained_ids(adapter : GuideRedisQueueAdapterExample::RedisQueueAdapter, queue : String) : Array(String)
  list_of_ids = [] of String
  while envelope = adapter.dequeue(queue)
    list_of_ids << envelope.id
  end
  list_of_ids
end

# How many attempts the guide's adapter makes before it refuses.
private def guide_attempts : UInt8
  GuideRedisQueueAdapterExample::RedisQueueAdapter::MAX_TRANSACTION_ATTEMPTS
end

# Queues *count* other clients, each writing the value job *id*'s stored
# queue already has back to its key between a read and EXEC: no change, but
# a write, so that many attempts of the next watched write abort.
private def conflict_on_stored_queue(client : GuideRedisQueueAdapterExample::Redis::Client, id : String, count : UInt8) : Nil
  count.times do
    client.store.list_of_other_clients << -> do
      client.store.set("job_queue:#{id}", client.store.get("job_queue:#{id}") || "default")
      nil
    end
  end
end

# Queues *count* other clients, each scheduling a job far in the future
# between promotion's read and EXEC, so that many promotion attempts abort.
private def conflict_on_scheduled_set(client : GuideRedisQueueAdapterExample::Redis::Client, count : UInt8) : Nil
  count.times do |attempt|
    client.store.list_of_other_clients << -> do
      client.store.zadd("scheduled", Float64::MAX, "far-future-#{attempt}")
      nil
    end
  end
end

describe "The guide's RedisQueueAdapter promotion and requeue (#2257)" do
  describe "#promote_due_jobs" do
    it "moves a due retry into its queue once" do
      _client, adapter, taken = guide_adapter_with_taken_job
      adapter.schedule(taken, Time.utc - 1.second)
      adapter.promote_due_jobs

      drained_ids(adapter, "default").should eq [taken.id]
    end

    it "promotes a job the earlier guide scheduled, with no job_queue key, into the queue its JSON names" do
      client = GuideRedisQueueAdapterExample::Redis::Client.new
      adapter = GuideRedisQueueAdapterExample::RedisQueueAdapter.new(client)
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "EarlierGuideJob", payload: "{}", queue: "mail")
      client.hset("jobs", envelope.id, envelope.to_json)
      client.store.zadd("scheduled", (Time.utc - 1.second).to_unix_f, envelope.id)
      adapter.promote_due_jobs

      scheduled_ids(client).should be_empty
      drained_ids(adapter, "mail").should eq [envelope.id]
    end

    context "at the boundary: another client writes the scheduled set between promotion's read and EXEC" do
      it "hands a job recorded dead and enqueued again in that window out once" do
        client, adapter, taken = guide_adapter_with_taken_job
        adapter.schedule(taken, Time.utc - 1.second)
        client.store.list_of_other_clients << -> do
          adapter.record_dead_job(taken, "boom")
          adapter.enqueue(taken)
          nil
        end
        adapter.promote_due_jobs

        client.store.list_of_other_clients.should be_empty
        drained_ids(adapter, "default").should eq [taken.id]
      end

      it "hands a retry another instance promoted in that window out once" do
        client, adapter, taken = guide_adapter_with_taken_job
        adapter.schedule(taken, Time.utc - 1.second)
        other_instance = GuideRedisQueueAdapterExample::RedisQueueAdapter.new(client)
        client.store.list_of_other_clients << -> do
          other_instance.promote_due_jobs
          nil
        end
        adapter.promote_due_jobs

        client.store.list_of_other_clients.should be_empty
        drained_ids(adapter, "default").should eq [taken.id]
      end

      it "reads the set again and promotes a job scheduled in that window on the same call" do
        client, adapter, taken = guide_adapter_with_taken_job
        adapter.schedule(taken, Time.utc - 2.seconds)
        later = Amber::Jobs::JobEnvelope.new(job_class: "LaterGuideJob", payload: "{}")
        client.store.list_of_other_clients << -> do
          adapter.schedule(later, Time.utc - 1.second)
          nil
        end
        adapter.promote_due_jobs

        scheduled_ids(client).should be_empty
        drained_ids(adapter, "default").should eq [taken.id, later.id]
      end

      it "hands a job rescheduled at the same score under another queue in that window out once, from the new queue" do
        client, adapter, taken = guide_adapter_with_taken_job
        at = Time.utc - 1.second
        adapter.schedule(taken, at)
        to_mail = taken
        to_mail.queue = "mail"
        client.store.list_of_other_clients << -> do
          adapter.schedule(to_mail, at)
          nil
        end
        adapter.promote_due_jobs

        client.store.list_of_other_clients.should be_empty
        drained_ids(adapter, "default").should be_empty
        drained_ids(adapter, "mail").should eq [taken.id]
      end

      it "commits on its last attempt after one fewer conflicts than its limit" do
        client, adapter, taken = guide_adapter_with_taken_job
        adapter.schedule(taken, Time.utc - 1.second)
        conflict_on_scheduled_set(client, guide_attempts - 1)
        adapter.promote_due_jobs

        client.store.list_of_other_clients.should be_empty
        drained_ids(adapter, "default").should eq [taken.id]
      end
    end

    context "just past the boundary: a conflict on every attempt" do
      it "refuses with the whole message and moves nothing" do
        client, adapter, taken = guide_adapter_with_taken_job
        adapter.schedule(taken, Time.utc - 1.second)
        conflict_on_scheduled_set(client, guide_attempts)
        error = expect_raises(GuideRedisQueueAdapterExample::RedisQueueAdapter::TransactionConflictError) { adapter.promote_due_jobs }
        error.message.should eq "promote_due_jobs gave up after 5 attempts: a watched key changed before EXEC each time"

        client.llen("queue:default").should eq 0
        scheduled_ids(client).should contain taken.id
      end
    end
  end

  describe "#enqueue" do
    it "moves a waiting job requeued under another queue name, so it is dequeued once" do
      client, adapter, envelope = guide_adapter_with_queued_job
      requeued = envelope
      requeued.queue = "mail"
      adapter.enqueue(requeued)

      client.llen("queue:default").should eq 0
      drained_ids(adapter, "mail").should eq [envelope.id]
    end

    context "at the boundary: another client requeues the job to a third queue between the read and EXEC" do
      it "reads the stored queue again, so one live id is left" do
        client, adapter, envelope = guide_adapter_with_queued_job
        other_instance = GuideRedisQueueAdapterExample::RedisQueueAdapter.new(client)
        to_third = envelope
        to_third.queue = "third"
        client.store.list_of_other_clients << -> do
          other_instance.enqueue(to_third)
          nil
        end
        to_mail = envelope
        to_mail.queue = "mail"
        adapter.enqueue(to_mail)

        client.store.list_of_other_clients.should be_empty
        drained_ids(adapter, "default").should be_empty
        drained_ids(adapter, "third").should be_empty
        drained_ids(adapter, "mail").should eq [envelope.id]
      end

      it "commits on its last attempt after one fewer conflicts than its limit" do
        client, adapter, envelope = guide_adapter_with_queued_job
        conflict_on_stored_queue(client, envelope.id, guide_attempts - 1)
        adapter.enqueue(envelope)

        client.store.list_of_other_clients.should be_empty
        drained_ids(adapter, "default").should eq [envelope.id]
      end
    end

    context "just past the boundary: a conflict on every attempt" do
      it "refuses with the whole message and leaves the stored id where it was" do
        client, adapter, envelope = guide_adapter_with_queued_job
        requeued = envelope
        requeued.queue = "mail"
        conflict_on_stored_queue(client, envelope.id, guide_attempts)
        error = expect_raises(GuideRedisQueueAdapterExample::RedisQueueAdapter::TransactionConflictError) { adapter.enqueue(requeued) }
        error.message.should eq "enqueue of job #{envelope.id} gave up after 5 attempts: a watched key changed before EXEC each time"

        client.llen("queue:default").should eq 1
        client.llen("queue:mail").should eq 0
      end
    end
  end

  describe "#schedule" do
    it "takes a waiting job's id out of its old queue when it is scheduled under another" do
      client, adapter, envelope = guide_adapter_with_queued_job
      requeued = envelope
      requeued.queue = "mail"
      adapter.schedule(requeued, Time.utc - 1.second)
      adapter.promote_due_jobs

      client.llen("queue:default").should eq 0
      drained_ids(adapter, "mail").should eq [envelope.id]
    end

    context "at the boundary: another client requeues the job to a third queue between the read and EXEC" do
      it "reads the stored queue again, so one live id is left once promoted" do
        client, adapter, envelope = guide_adapter_with_queued_job
        other_instance = GuideRedisQueueAdapterExample::RedisQueueAdapter.new(client)
        to_third = envelope
        to_third.queue = "third"
        client.store.list_of_other_clients << -> do
          other_instance.enqueue(to_third)
          nil
        end
        to_mail = envelope
        to_mail.queue = "mail"
        adapter.schedule(to_mail, Time.utc - 1.second)
        adapter.promote_due_jobs

        drained_ids(adapter, "third").should be_empty
        drained_ids(adapter, "mail").should eq [envelope.id]
      end

      it "commits on its last attempt after one fewer conflicts than its limit" do
        client, adapter, envelope = guide_adapter_with_queued_job
        conflict_on_stored_queue(client, envelope.id, guide_attempts - 1)
        adapter.schedule(envelope, Time.utc - 1.second)

        client.store.list_of_other_clients.should be_empty
        scheduled_ids(client).should eq [envelope.id]
      end
    end

    context "just past the boundary: a conflict on every attempt" do
      it "refuses with the whole message and schedules nothing" do
        client, adapter, envelope = guide_adapter_with_queued_job
        conflict_on_stored_queue(client, envelope.id, guide_attempts)
        error = expect_raises(GuideRedisQueueAdapterExample::RedisQueueAdapter::TransactionConflictError) { adapter.schedule(envelope, Time.utc - 1.second) }
        error.message.should eq "schedule of job #{envelope.id} gave up after 5 attempts: a watched key changed before EXEC each time"

        scheduled_ids(client).should be_empty
        client.llen("queue:default").should eq 1
      end
    end
  end

  describe "#record_dead_job" do
    it "removes the id from the queue the job was requeued under" do
      client, adapter, taken = guide_adapter_with_taken_job
      requeued = taken
      requeued.queue = "mail"
      adapter.enqueue(requeued)
      adapter.record_dead_job(taken, "boom")

      client.llen("queue:mail").should eq 0
      drained_ids(adapter, "mail").should be_empty
    end

    context "at the boundary: another client requeues the job to a third queue between the read and EXEC" do
      it "reads the stored queue again and removes the id from the third queue" do
        client, adapter, taken = guide_adapter_with_taken_job
        other_instance = GuideRedisQueueAdapterExample::RedisQueueAdapter.new(client)
        to_third = taken
        to_third.queue = "third"
        client.store.list_of_other_clients << -> do
          other_instance.enqueue(to_third)
          nil
        end
        adapter.record_dead_job(taken, "boom")

        client.store.list_of_other_clients.should be_empty
        client.llen("queue:third").should eq 0
      end

      it "commits on its last attempt after one fewer conflicts than its limit" do
        client, adapter, taken = guide_adapter_with_taken_job
        conflict_on_stored_queue(client, taken.id, guide_attempts - 1)
        adapter.record_dead_job(taken, "boom")

        client.store.list_of_other_clients.should be_empty
        adapter.dead_jobs.map(&.id).should eq [taken.id]
      end
    end

    context "just past the boundary: a conflict on every attempt" do
      it "refuses with the whole message and records nothing dead" do
        client, adapter, taken = guide_adapter_with_taken_job
        conflict_on_stored_queue(client, taken.id, guide_attempts)
        error = expect_raises(GuideRedisQueueAdapterExample::RedisQueueAdapter::TransactionConflictError) { adapter.record_dead_job(taken, "boom") }
        error.message.should eq "dead record of job #{taken.id} gave up after 5 attempts: a watched key changed before EXEC each time"

        adapter.dead_jobs.should be_empty
      end
    end
  end

  describe "#mark_dead" do
    it "removes the id from the queue the job was requeued under" do
      client, adapter, envelope = guide_adapter_with_queued_job
      requeued = envelope
      requeued.queue = "mail"
      adapter.enqueue(requeued)
      adapter.mark_dead(envelope.id, "boom")

      client.llen("queue:mail").should eq 0
      adapter.dead_jobs.map(&.id).should eq [envelope.id]
    end

    context "at the boundary: another client requeues the job to a third queue between the read and EXEC" do
      it "reads the stored queue again and removes the id from the third queue" do
        client, adapter, envelope = guide_adapter_with_queued_job
        other_instance = GuideRedisQueueAdapterExample::RedisQueueAdapter.new(client)
        to_third = envelope
        to_third.queue = "third"
        client.store.list_of_other_clients << -> do
          other_instance.enqueue(to_third)
          nil
        end
        adapter.mark_dead(envelope.id, "boom")

        client.store.list_of_other_clients.should be_empty
        client.llen("queue:third").should eq 0
        drained_ids(adapter, "third").should be_empty
      end

      it "commits on its last attempt after one fewer conflicts than its limit" do
        client, adapter, envelope = guide_adapter_with_queued_job
        conflict_on_stored_queue(client, envelope.id, guide_attempts - 1)
        adapter.mark_dead(envelope.id, "boom")

        client.store.list_of_other_clients.should be_empty
        adapter.dead_jobs.map(&.id).should eq [envelope.id]
      end
    end

    context "just past the boundary: a conflict on every attempt" do
      it "refuses with the whole message and marks nothing dead" do
        client, adapter, envelope = guide_adapter_with_queued_job
        conflict_on_stored_queue(client, envelope.id, guide_attempts)
        error = expect_raises(GuideRedisQueueAdapterExample::RedisQueueAdapter::TransactionConflictError) { adapter.mark_dead(envelope.id, "boom") }
        error.message.should eq "dead mark of job #{envelope.id} gave up after 5 attempts: a watched key changed before EXEC each time"

        adapter.dead_jobs.should be_empty
        client.llen("queue:default").should eq 1
      end
    end
  end
end

# A client and adapter whose stored job *envelope* has JSON that cannot be
# parsed and no "job_queue:<id>" key, so reading its stored queue raises
# inside the WATCH block, before MULTI.
private def guide_adapter_with_unreadable_job : {GuideRedisQueueAdapterExample::Redis::Client, GuideRedisQueueAdapterExample::RedisQueueAdapter, Amber::Jobs::JobEnvelope}
  client = GuideRedisQueueAdapterExample::Redis::Client.new
  adapter = GuideRedisQueueAdapterExample::RedisQueueAdapter.new(client)
  envelope = Amber::Jobs::JobEnvelope.new(job_class: "UnreadableGuideJob", payload: "{}")
  client.hset("jobs", envelope.id, "not json")
  {client, adapter, envelope}
end

describe "The guide's RedisQueueAdapter hands its connection back unwatched (#2264)" do
  describe "#enqueue" do
    it "leaves no key watched after it commits" do
      client, adapter, envelope = guide_adapter_with_queued_job
      adapter.enqueue(envelope)

      client.connection.watched_keys.should be_empty
    end

    context "at the boundary: it commits on its last attempt" do
      it "leaves no key watched" do
        client, adapter, envelope = guide_adapter_with_queued_job
        conflict_on_stored_queue(client, envelope.id, guide_attempts - 1)
        adapter.enqueue(envelope)

        client.store.list_of_other_clients.should be_empty
        client.connection.watched_keys.should be_empty
      end
    end

    context "just past the boundary: the block raises before MULTI" do
      it "raises the parse error and leaves no key watched" do
        client, adapter, envelope = guide_adapter_with_unreadable_job
        error = expect_raises(JSON::ParseException) { adapter.enqueue(envelope) }
        error.message.should eq "Unexpected char 'o' at line 1, column 2"

        client.connection.watched_keys.should be_empty
      end
    end
  end

  describe "#schedule" do
    it "leaves no key watched after it commits" do
      client, adapter, envelope = guide_adapter_with_queued_job
      adapter.schedule(envelope, Time.utc + 1.minute)

      client.connection.watched_keys.should be_empty
    end

    context "at the boundary: it commits on its last attempt" do
      it "leaves no key watched" do
        client, adapter, envelope = guide_adapter_with_queued_job
        conflict_on_stored_queue(client, envelope.id, guide_attempts - 1)
        adapter.schedule(envelope, Time.utc + 1.minute)

        client.store.list_of_other_clients.should be_empty
        client.connection.watched_keys.should be_empty
      end
    end

    context "just past the boundary: the block raises before MULTI" do
      it "raises the parse error and leaves no key watched" do
        client, adapter, envelope = guide_adapter_with_unreadable_job
        error = expect_raises(JSON::ParseException) { adapter.schedule(envelope, Time.utc + 1.minute) }
        error.message.should eq "Unexpected char 'o' at line 1, column 2"

        client.connection.watched_keys.should be_empty
      end
    end
  end

  describe "#promote_due_jobs" do
    it "leaves no key watched after it moves a due job" do
      client, adapter, taken = guide_adapter_with_taken_job
      adapter.schedule(taken, Time.utc - 1.second)
      adapter.promote_due_jobs

      drained_ids(adapter, "default").should eq [taken.id]
      client.connection.watched_keys.should be_empty
    end

    context "at the boundary: nothing is due, so it writes nothing" do
      it "leaves no key watched" do
        client = GuideRedisQueueAdapterExample::Redis::Client.new
        adapter = GuideRedisQueueAdapterExample::RedisQueueAdapter.new(client)
        adapter.promote_due_jobs

        client.connection.watched_keys.should be_empty
      end
    end

    context "just past the boundary: the block raises before MULTI" do
      it "raises the parse error and leaves no key watched" do
        client, adapter, envelope = guide_adapter_with_unreadable_job
        client.store.zadd("scheduled", (Time.utc - 1.second).to_unix_f, envelope.id)
        error = expect_raises(JSON::ParseException) { adapter.promote_due_jobs }
        error.message.should eq "Unexpected char 'o' at line 1, column 2"

        client.connection.watched_keys.should be_empty
      end
    end
  end

  describe "#record_dead_job" do
    it "leaves no key watched after it commits" do
      client, adapter, envelope = guide_adapter_with_queued_job
      adapter.record_dead_job(envelope, "boom")

      client.connection.watched_keys.should be_empty
    end

    context "at the boundary: it commits on its last attempt" do
      it "leaves no key watched" do
        client, adapter, envelope = guide_adapter_with_queued_job
        conflict_on_stored_queue(client, envelope.id, guide_attempts - 1)
        adapter.record_dead_job(envelope, "boom")

        client.store.list_of_other_clients.should be_empty
        client.connection.watched_keys.should be_empty
      end
    end

    context "just past the boundary: the block raises before MULTI" do
      it "raises the parse error and leaves no key watched" do
        client, adapter, envelope = guide_adapter_with_unreadable_job
        error = expect_raises(JSON::ParseException) { adapter.record_dead_job(envelope, "boom") }
        error.message.should eq "Unexpected char 'o' at line 1, column 2"

        client.connection.watched_keys.should be_empty
      end
    end
  end

  describe "#mark_dead" do
    it "leaves no key watched after it commits" do
      client, adapter, envelope = guide_adapter_with_queued_job
      adapter.mark_dead(envelope.id, "boom")

      client.connection.watched_keys.should be_empty
    end

    context "at the boundary: it commits on its last attempt" do
      it "leaves no key watched" do
        client, adapter, envelope = guide_adapter_with_queued_job
        conflict_on_stored_queue(client, envelope.id, guide_attempts - 1)
        adapter.mark_dead(envelope.id, "boom")

        client.store.list_of_other_clients.should be_empty
        client.connection.watched_keys.should be_empty
      end
    end

    context "just past the boundary: the block raises before MULTI" do
      it "raises the parse error and leaves no key watched" do
        client, adapter, envelope = guide_adapter_with_unreadable_job
        error = expect_raises(JSON::ParseException) { adapter.mark_dead(envelope.id, "boom") }
        error.message.should eq "Unexpected char 'o' at line 1, column 2"

        client.connection.watched_keys.should be_empty
      end
    end
  end
end

describe "The guide's RedisQueueAdapter commits once when the pool reruns a watch block (#2266)" do
  describe "#watching" do
    it "commits once when no connection is lost" do
      client, adapter, envelope = guide_adapter_with_queued_job
      commits_before = client.store.exec_count
      adapter.enqueue(envelope)

      client.store.exec_count.should eq commits_before + 1
      drained_ids(adapter, "default").should eq [envelope.id]
    end

    context "at the boundary: the connection is lost at UNWATCH after EXEC on all but the last attempt" do
      it "reruns only the UNWATCH, so the enqueue commits once" do
        client, adapter, envelope = guide_adapter_with_queued_job
        commits_before = client.store.exec_count
        client.store.unwatches_to_lose = GuideRedisQueueAdapterExample::Redis::Client::WATCH_ATTEMPTS - 1
        adapter.enqueue(envelope)

        client.store.unwatches_to_lose.should eq 0
        client.store.exec_count.should eq commits_before + 1
        client.connection.watched_keys.should be_empty
        drained_ids(adapter, "default").should eq [envelope.id]
      end

      it "moves a due job once" do
        client, adapter, taken = guide_adapter_with_taken_job
        adapter.schedule(taken, Time.utc - 1.second)
        commits_before = client.store.exec_count
        client.store.unwatches_to_lose = GuideRedisQueueAdapterExample::Redis::Client::WATCH_ATTEMPTS - 1
        adapter.promote_due_jobs

        client.store.exec_count.should eq commits_before + 1
        drained_ids(adapter, "default").should eq [taken.id]
      end
    end

    context "just past the boundary: the connection is lost at UNWATCH on every attempt" do
      it "refuses with the pool's whole message after one commit" do
        client, adapter, envelope = guide_adapter_with_queued_job
        commits_before = client.store.exec_count
        client.store.unwatches_to_lose = GuideRedisQueueAdapterExample::Redis::Client::WATCH_ATTEMPTS
        error = expect_raises(GuideRedisQueueAdapterExample::Redis::PoolRetryAttemptsExceeded) { adapter.enqueue(envelope) }
        error.message.should eq "the pool lost a connection on each of 3 attempts"

        client.store.exec_count.should eq commits_before + 1
        drained_ids(adapter, "default").should eq [envelope.id]
      end
    end

    context "at the boundary: the connection is lost at a read before MULTI on all but the last attempt" do
      it "runs the block again, which commits without using up a transaction attempt" do
        client, adapter, envelope = guide_adapter_with_queued_job
        commits_before = client.store.exec_count
        client.store.reads_to_lose = GuideRedisQueueAdapterExample::Redis::Client::WATCH_ATTEMPTS - 1
        conflict_on_stored_queue(client, envelope.id, guide_attempts - 1)
        adapter.enqueue(envelope)

        client.store.reads_to_lose.should eq 0
        client.store.list_of_other_clients.should be_empty
        client.store.exec_count.should eq commits_before + 1
        drained_ids(adapter, "default").should eq [envelope.id]
      end
    end

    context "the EXEC reply is lost after the server committed" do
      it "runs the block again, which reads the committed state and leaves one waiting copy" do
        client, adapter, envelope = guide_adapter_with_queued_job
        commits_before = client.store.exec_count
        client.store.exec_replies_to_lose = 1_u8
        adapter.enqueue(envelope)

        client.store.exec_replies_to_lose.should eq 0
        client.store.exec_count.should eq commits_before + 2
        client.connection.watched_keys.should be_empty
        drained_ids(adapter, "default").should eq [envelope.id]
      end
    end

    context "just past the boundary: the connection is lost at a read before MULTI on every attempt" do
      it "refuses with the pool's whole message and commits nothing" do
        client, adapter, envelope = guide_adapter_with_queued_job
        commits_before = client.store.exec_count
        client.store.reads_to_lose = GuideRedisQueueAdapterExample::Redis::Client::WATCH_ATTEMPTS
        error = expect_raises(GuideRedisQueueAdapterExample::Redis::PoolRetryAttemptsExceeded) { adapter.enqueue(envelope) }
        error.message.should eq "the pool lost a connection on each of 3 attempts"

        client.store.exec_count.should eq commits_before
        client.connection.watched_keys.should be_empty
      end
    end
  end
end
