require "sync/mutex"
require "sync/condition_variable"

module Amber
  class Server
    # The call lock of a response output (design AC12, review 1, finding
    # M1): `IO::Buffered` keeps its `@out_count` and buffer pointer
    # unsynchronized, so an output's calls (`#write`, `#write_byte`,
    # `#flush`, `#close`, and the HTTP/2 handle's calls) run one at a time
    # while holding it. It is fiber-aware and reentrant: a call that reaches
    # another on the same output (`#close` flushing) runs at once.
    #
    # Each HTTP/2 output has its own. The responses of one HTTP/1.1
    # connection share their `RequestSlotSource`'s: the connection serves
    # one request at a time, and an output of a finished request fails at
    # its first counted entry, so a shared lock serializes nothing a lock of
    # its own would not, and the output stays within eleven 16-byte granules
    # of the collector's heap.
    #
    # Unlike `Mutex`, it can be tried (`#try_synchronize`): the end of a
    # request does not wait behind a writer stuck on a slow connection; it
    # retires the busy output instead, which quarantines that writer's lease
    # and ends the connection. A fiber that has to wait sleeps on one
    # process-wide `Sync::Mutex` and condition variable, which an unlock
    # broadcasts to only while some fiber waits: two calls contending for
    # one output are rare (a handler and a fiber it started writing the same
    # response), so a shared room costs less than one per lock.
    #
    # The lease word, writer count and retirement stay outside the lock:
    # `#retire` never takes it.
    class OutputCallLock
      # Where fibers waiting for a busy lock sleep, whichever lock it is;
      # each wakes on every unlock while it waits and tries its own lock
      # again.
      # :nodoc:
      class WaitRoom
        getter mutex = Sync::Mutex.new
        getter condition : Sync::ConditionVariable
        # Fibers inside `#lock`'s slow path, on any lock.
        getter waiter_count = Atomic(Int32).new(0)

        def initialize
          @condition = Sync::ConditionVariable.new(@mutex)
        end
      end

      WAIT_ROOM = WaitRoom.new

      # The fiber holding the lock, `nil` when none does.
      @holder = Atomic(Fiber?).new(nil)

      # Runs the block holding the lock, waiting for it while another fiber
      # holds it. A call the holding fiber makes inside its own runs at once.
      def synchronize(& : -> T) : T forall T
        return yield if @holder.get.same?(Fiber.current)
        lock
        begin
          yield
        ensure
          unlock
        end
      end

      # Runs the block holding the lock when it is free or the current fiber
      # already holds it, and returns `true`; returns `false` at once,
      # without running the block, while another fiber holds it.
      def try_synchronize(&) : Bool
        current = Fiber.current
        if @holder.get.same?(current)
          yield
          return true
        end
        return false unless @holder.compare_and_set(nil, current)[1]
        begin
          yield
        ensure
          unlock
        end
        true
      end

      # Whether a fiber holds the lock now.
      def held? : Bool
        !@holder.get.nil?
      end

      private def lock : Nil
        current = Fiber.current
        return if @holder.compare_and_set(nil, current)[1]
        room = WAIT_ROOM
        room.mutex.synchronize do
          # Counted before the attempt: an unlock that reads 0 came before
          # it, so the attempt sees the lock free.
          room.waiter_count.add(1)
          begin
            until @holder.compare_and_set(nil, current)[1]
              room.condition.wait
            end
          ensure
            room.waiter_count.sub(1)
          end
        end
      end

      private def unlock : Nil
        @holder.set(nil)
        room = WAIT_ROOM
        return if room.waiter_count.get == 0
        room.mutex.synchronize { room.condition.broadcast }
      end
    end
  end
end
