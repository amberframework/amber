# Waits on a channel a spec's fibers send to, with a deadline that fails the
# example naming what never arrived.
module SpecSignal
  # Receives what *channel* sends, or fails naming *what* after *timeout*.
  def self.receive_or_fail(channel : Channel(T), what : String, timeout : Time::Span = 5.seconds) : T forall T
    select
    when value = channel.receive
      value
    when timeout(timeout)
      fail "timed out waiting for #{what}"
    end
  end
end
