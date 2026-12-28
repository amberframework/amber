require "../../spec_helper"

private alias Deadline = Amber::Server::ConnectionDeadline

# Counts how often the response's deadline is set and shows what the reaper
# would enforce.
private class CountedDeadline < Deadline
  getter times_response_deadline_set = 0_u32

  # The deadline of the response's writes, kept from its first write on.
  def response_deadline : Time::Instant?
    @response_write_deadline
  end

  # The accepted bytes that have not extended the deadline yet.
  def bytes_toward_extension : Int32
    @bytes_accepted_since_extension
  end

  # Whether the reaper now enforces exactly *instant*, or nothing for nil.
  def enforces?(instant : Time::Instant?) : Bool
    enforced = @deadline_nanoseconds.get
    return enforced == NO_DEADLINE unless instant
    enforced == (instant - @epoch).total_nanoseconds.to_i64
  end

  private def move_to(state : State, deadline : Time::Instant?) : Nil
    @times_response_deadline_set += 1_u32 if state.writing_response?
    super
  end
end

# Broken on purpose: an extension inside a shared write stays unknown to the
# reaper, which would close a client that keeps reading.
private class StaleDeadline < CountedDeadline
  private def note_bytes_accepted(byte_count : Int32) : Nil
    enforced = @deadline_nanoseconds.get
    super
    @deadline_nanoseconds.set(enforced)
  end
end

private RULE = "Rule: while a response is written, the reaper enforces the write timeout after its first write, " \
               "moved on each time the client has accepted another 65,536 bytes, however the writes are grouped."

# Writes every list of up to four pieces, separately and under one shared
# deadline. Returns the cases, or the first one that breaks `RULE`.
private def walk_writes(deadline_class : T.class) : UInt32 | String forall T
  piece_sizes = {1, 65_534, 65_535, 65_536}
  cases = 0_u32
  (1..4).each do |piece_count|
    (piece_sizes.size ** piece_count).times do |choice|
      {false, true}.each do |shared|
        now = Time.instant
        deadline = deadline_class.new(IO::Memory.new, Amber::Server::ConnectionTimeouts.new(write: 10.seconds), now)
        deadline.start_handling_request
        accepted = 0
        broken = nil.as(String?)
        write_pieces = -> do
          remaining = choice
          piece_count.times do
            size = piece_sizes[remaining % piece_sizes.size]
            remaining //= piece_sizes.size
            before = deadline.response_deadline
            deadline.writing_response(size) do
              broken ||= "a write under another deadline" unless deadline.enforces?(deadline.response_deadline)
            end
            after = deadline.response_deadline
            accepted += size
            extends = accepted >= 65_536
            accepted = 0 if extends
            broken ||= "#{size} bytes #{extends ? "did not extend" : "extended"} the deadline" if before && (after != before) != extends
            broken ||= "#{deadline.bytes_toward_extension} bytes counted instead of #{accepted}" if deadline.bytes_toward_extension != accepted
            broken ||= "a missed extension" if shared && !deadline.enforces?(after)
          end
        end
        shared ? deadline.writing_response { write_pieces.call } : write_pieces.call
        broken ||= "a deadline left after the writes" unless deadline.enforces?(nil) && deadline.state.handling_request?
        return "#{RULE} Choice #{choice} of #{piece_count} pieces, shared #{shared}: #{broken}" if broken
        cases += 1_u32
      end
    end
  end
  cases
end

private def write_response_with(field_count : Int32) : {CountedDeadline, String}
  wire = IO::Memory.new
  deadline = CountedDeadline.new(wire, Amber::Server::ConnectionTimeouts.new(write: 10.seconds), Time.instant)
  connection = Amber::Server::ConnectionWithDeadlines.new(wire, deadline)
  deadline.start_handling_request
  response = Amber::Server::SlotResponse.new(connection, Amber::Server::RequestSlotSource.new(nil, 4_096_u32))
  field_count.times { |index| response.headers["X-Field-#{index}"] = "value" }
  response.print "hello"
  response.close
  {deadline, wire.to_s}
end

describe Amber::Server::ConnectionDeadline do
  describe "#writing_response" do
    it "keeps one rule for separate writes and for writes that share a deadline" do
      walk_writes(CountedDeadline).should eq 680_u32
    end

    it "fails the walk when an extension does not reach the reaper" do
      walk_writes(StaleDeadline).as?(String).to_s.should start_with(RULE)
    end

    it "keeps the outer deadline when a shared write fails, and counts none of its bytes" do
      deadline = CountedDeadline.new(IO::Memory.new, Amber::Server::ConnectionTimeouts.new(write: 10.seconds), Time.instant)
      deadline.start_handling_request
      expect_raises(IO::Error, "client gone") do
        deadline.writing_response { deadline.writing_response(100) { raise IO::Error.new("client gone") } }
      end
      deadline.bytes_toward_extension.should eq 0
      deadline.state.handling_request?.should be_true
      deadline.enforces?(nil).should be_true
    end

    it "is set as often for a head of forty fields as for a head without fields" do
      bare, _ = write_response_with(0)
      full, wire = write_response_with(40)
      full.times_response_deadline_set.should eq bare.times_response_deadline_set
      wire.should start_with("HTTP/1.1 200 OK\r\nX-Field-0: value\r\n")
      wire.should end_with("X-Field-39: value\r\nContent-Length: 5\r\n\r\nhello")
      full.bytes_toward_extension.should eq wire.bytesize
    end

    context "at the boundary: 65,535 bytes accepted inside a shared write" do
      it "keeps the deadline of the first write" do
        deadline = CountedDeadline.new(IO::Memory.new, Amber::Server::ConnectionTimeouts.new(write: 10.seconds), Time.instant)
        deadline.start_handling_request
        deadline.writing_response do
          first_deadline = deadline.response_deadline
          deadline.writing_response(65_535) { }
          deadline.response_deadline.should eq first_deadline
          deadline.enforces?(first_deadline).should be_true
        end
      end
    end

    context "just past the boundary: 65,536 bytes accepted inside a shared write" do
      it "moves the deadline on, also for the reaper" do
        deadline = CountedDeadline.new(IO::Memory.new, Amber::Server::ConnectionTimeouts.new(write: 10.seconds), Time.instant)
        deadline.start_handling_request
        deadline.writing_response do
          first_deadline = deadline.response_deadline
          deadline.writing_response(65_536) { }
          deadline.response_deadline.should_not eq first_deadline
          deadline.enforces?(first_deadline).should be_false
          deadline.enforces?(deadline.response_deadline).should be_true
        end
      end
    end
  end
end
