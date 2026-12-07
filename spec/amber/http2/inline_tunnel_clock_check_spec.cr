require "../../spec_helper"

ExampleDeadline.cover_this_file

private class ClockCheckSpecHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
  end
end

# A connection whose inline tunnel's handler goes back to its socket read
# and to its work when the spec says so, in the lock takes
# `ServeConnection` does it in. It can also go back to work at either of
# the two points of `#check_inline_tunnel_clock` where that races with a
# check that takes no lock. It lives in `Amber::HTTP2` because the types in
# the signatures of inherited methods that other specs reopen are looked up
# from the subclass.
class Amber::HTTP2::ClockCheckSpecConnection < Amber::HTTP2::ServeConnection
  enum ReturnToWork
    Never
    # After the check saw the handler in its socket read, before it marks
    # the connection unlisted.
    BeforeUnlisting
    # After the check marked the connection unlisted, before it looks at
    # the handler again.
    AfterUnlisting
  end

  # When the handler goes back to its work during the next check.
  property return_to_work = ReturnToWork::Never

  def initialize(inline_serve_limit : Time::Span = 1.minute)
    policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
    super(IO::Memory.new, ClockCheckSpecHandler.new, policy, inline_serve_limit: inline_serve_limit)
    stream = Amber::HTTP2::Stream.new(self, 1, [Mica::HPACK::Header.new(":method", "CONNECT")], true)
    @streams[1] = stream
    @inline_tunnel = stream
    @stream_served_inline = stream
  end

  def wait_on_socket : Nil
    @lock.synchronize do
      @is_tunnel_reading_socket.set(true)
      @inline_serve_started_at = nil
    end
  end

  def go_back_to_work : Nil
    @lock.synchronize do
      @is_tunnel_reading_socket.set(false)
      start_inline_tunnel_clock(Time.instant)
    end
  end

  # Marks the connection listed, as the sweep that checks it finds it, and
  # not in the process's own sweep, which would check it beside the spec.
  def mark_listed : Nil
    @lock.synchronize { @is_listed_in_inline_tunnel_sweep.set(true) }
  end

  def listed? : Bool
    @is_listed_in_inline_tunnel_sweep.get
  end

  # Has the process's sweep drop the connection at its next look.
  def end_for_spec : Nil
    @lock.synchronize { @is_over = true }
  end

  def serves_tunnel_inline? : Bool
    @lock.synchronize { !@stream_served_inline.nil? }
  end

  def start_handlers_of_no_new_streams : Nil
    start_handlers_of_new_streams(nil)
  end

  # As for a read that opened the one stream the reader serves itself.
  def start_handlers_beside_the_stream_served_inline : Nil
    stream = @streams[1]
    @list_of_new_streams << stream
    start_handlers_of_new_streams(stream)
  end

  private def tunnel_handler_reads_socket? : Bool
    case return_to_work
    when .before_unlisting?
      reads_socket = super
      self.return_to_work = :never
      go_back_to_work
      reads_socket
    when .after_unlisting?
      if listed?
        super
      else
        self.return_to_work = :never
        go_back_to_work
        super
      end
    else
      super
    end
  end
end

module Amber::HTTP2
  describe ServeConnection do
    describe "#check_inline_tunnel_clock" do
      it "drops a handler back in its socket read without taking the connection's lock" do
        connection = ClockCheckSpecConnection.new
        connection.mark_listed
        connection.wait_on_socket
        {% if flag?(:release) && !flag?(:amber_checked_locks) %}
          connection.check_inline_tunnel_clock.should be_false
        {% else %}
          # The lock is checked, so a check that took it here would raise.
          connection.@lock.synchronize { connection.check_inline_tunnel_clock.should be_false }
        {% end %}
        connection.listed?.should be_false
      end

      it "keeps a handler at its work listed" do
        connection = ClockCheckSpecConnection.new
        connection.mark_listed
        connection.wait_on_socket
        connection.go_back_to_work
        connection.check_inline_tunnel_clock.should be_true
        connection.listed?.should be_true
      end

      it "hands reading off and unlists a handler at its work past the inline serve limit" do
        connection = ClockCheckSpecConnection.new(inline_serve_limit: Time::Span.zero)
        connection.mark_listed
        connection.wait_on_socket
        connection.go_back_to_work
        connection.serves_tunnel_inline?.should be_true
        connection.check_inline_tunnel_clock.should be_false
        connection.serves_tunnel_inline?.should be_false
        connection.listed?.should be_false
      end

      it "keeps listed a handler that goes back to work, still listed, just before the check unlists it" do
        connection = ClockCheckSpecConnection.new
        connection.mark_listed
        connection.wait_on_socket
        connection.return_to_work = :before_unlisting
        connection.check_inline_tunnel_clock.should be_true
        connection.listed?.should be_true
        InlineTunnelSweep::INSTANCE.lists_at_work?(connection).should be_false
      end

      it "leaves a handler that listed itself again during the check listed once" do
        connection = ClockCheckSpecConnection.new
        connection.mark_listed
        connection.wait_on_socket
        connection.return_to_work = :after_unlisting
        connection.check_inline_tunnel_clock.should be_false
        # Listed by its own `#start_inline_tunnel_clock`.
        connection.listed?.should be_true
      ensure
        connection.try &.end_for_spec
      end
    end

    describe "#start_handlers_of_new_streams" do
      it "allocates nothing for a read that opened no stream" do
        connection = ClockCheckSpecConnection.new
        bytes_allocated = bytes_allocated_by do
          100_000.times { connection.start_handlers_of_no_new_streams }
        end
        # One captured variable per call would be 1.6 MB; the allowance is
        # for other fibers of the spec process.
        bytes_allocated.should be < 400_000
      end

      it "allocates nothing for a read that opened only the stream the reader serves itself" do
        connection = ClockCheckSpecConnection.new
        bytes_allocated = bytes_allocated_by do
          100_000.times { connection.start_handlers_beside_the_stream_served_inline }
        end
        bytes_allocated.should be < 400_000
      end
    end
  end
end
