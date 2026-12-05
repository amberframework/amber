require "../../spec_helper"

describe Amber::Server::OutputCallLock do
  describe "#synchronize" do
    # Execution contexts arrived in Crystal 1.22; on the lowest Crystal
    # shard.yml declares this case is left out, as the slot fuzz specs are.
    {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
      it "runs one call at a time, on 4 threads" do
        lock = Amber::Server::OutputCallLock.new
        context = Fiber::ExecutionContext::Parallel.new("call-lock", 4)
        inside = Atomic(Int32).new(0)
        most_inside = Atomic(Int32).new(0)
        done = Channel(Nil).new(8)
        8.times do
          context.spawn do
            500.times do
              lock.synchronize do
                most_inside.max(inside.add(1) + 1)
                Fiber.yield
                inside.sub(1)
              end
            end
            done.send(nil)
          end
        end
        8.times { done.receive }
        most_inside.get.should eq 1
        lock.held?.should be_false
      end
    {% end %}

    context "at the boundary: the holding fiber calls again inside its own call" do
      it "runs the inner call at once and keeps the lock until the outer call ends" do
        lock = Amber::Server::OutputCallLock.new
        list_of_steps = [] of String
        lock.synchronize do
          lock.synchronize { list_of_steps << "inner" }
          lock.held?.should be_true
          list_of_steps << "outer"
        end
        list_of_steps.should eq ["inner", "outer"]
        lock.held?.should be_false
      end
    end

    context "just past the boundary: another fiber holds the lock" do
      it "waits until that fiber's call ends" do
        lock = Amber::Server::OutputCallLock.new
        release = Channel(Nil).new
        holding = Channel(Nil).new
        list_of_steps = [] of String
        spawn do
          lock.synchronize do
            holding.send(nil)
            release.receive
            list_of_steps << "holder"
          end
        end
        holding.receive
        waiter_done = Channel(Nil).new
        spawn do
          lock.synchronize { list_of_steps << "waiter" }
          waiter_done.send(nil)
        end
        sleep 10.milliseconds
        list_of_steps.should be_empty
        release.send(nil)
        waiter_done.receive
        list_of_steps.should eq ["holder", "waiter"]
      end
    end
  end

  describe "#try_synchronize" do
    it "runs the block and returns true when the lock is free" do
      lock = Amber::Server::OutputCallLock.new
      ran = false
      lock.try_synchronize { ran = lock.held? }.should be_true
      ran.should be_true
      lock.held?.should be_false
    end

    context "at the boundary: the current fiber already holds the lock" do
      it "runs the block and returns true" do
        lock = Amber::Server::OutputCallLock.new
        ran = false
        lock.synchronize do
          lock.try_synchronize { ran = true }.should be_true
          lock.held?.should be_true
        end
        ran.should be_true
      end
    end

    context "just past the boundary: another fiber holds the lock" do
      it "returns false at once without running the block" do
        lock = Amber::Server::OutputCallLock.new
        release = Channel(Nil).new
        holding = Channel(Nil).new
        spawn do
          lock.synchronize do
            holding.send(nil)
            release.receive
          end
        end
        holding.receive
        ran = false
        lock.try_synchronize { ran = true }.should be_false
        ran.should be_false
        release.send(nil)
      end
    end
  end

  describe "#held?" do
    it "is false with no call running" do
      Amber::Server::OutputCallLock.new.held?.should be_false
    end

    context "at the boundary: inside a call" do
      it "is true" do
        lock = Amber::Server::OutputCallLock.new
        lock.synchronize { lock.held?.should be_true }
      end
    end

    context "just past the boundary: the call raised" do
      it "is false again" do
        lock = Amber::Server::OutputCallLock.new
        expect_raises(Exception, "call failed") do
          lock.synchronize { raise "call failed" }
        end
        lock.held?.should be_false
      end
    end
  end
end
