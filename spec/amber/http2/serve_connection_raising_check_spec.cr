require "../../spec_helper"

# A real connection whose watchdog check keeps raising (amber#1535 review 2).
# `ServeConnection#abort` queues a check for now; before the retry delay won
# over it, the watchdog fiber re-checked the connection in a loop without
# yielding, and the whole process froze at 100% CPU.

class Amber::HTTP2::ServeConnection
  # Spec only: every watchdog check raises, as a bug at its top would.
  property? spec_raises_in_watchdog_check = false

  def check_deadlines_for_watchdog : Time::Span?
    raise "spec: the watchdog check keeps failing" if spec_raises_in_watchdog_check?
    previous_def
  end
end

private class RaisingCheckSpecHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context)
    context.response.print "hello"
  end
end

describe Amber::HTTP2::ServeConnection do
  it "lets other fibers run and still ends when its watchdog check keeps raising" do
    reader, writer = IO.pipe
    socket = IO::Stapled.new(reader, IO::Memory.new)
    policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
    connection = Amber::HTTP2::ServeConnection.new(socket, RaisingCheckSpecHandler.new, policy)
    connection.spec_raises_in_watchdog_check = true
    performed = Channel(Nil).new(1)
    spawn(name: "raising check spec perform") do
      connection.perform
    ensure
      performed.send(nil)
    end
    # Before the fix the process froze outright; 5 seconds leaves a slow CI
    # host room for ten 20 ms sleeps.
    started_at = Time.instant
    10.times { sleep 20.milliseconds }
    (Time.instant - started_at).should be < 5.seconds
    # The client goes away: the reader sees the end.
    writer.close
    select
    when performed.receive
    when timeout(5.seconds)
      fail "perform did not return"
    end
    connection.over?.should be_true
  end
end
