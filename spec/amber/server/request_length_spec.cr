require "../../spec_helper"

# Exercises the loop's rule separately from the header arrays Crystal creates
# before Amber receives the request.
private class RequestLengthProbe < Amber::Server::RequestLoop
  # Checks the same field values as the connection's request loop.
  def accepts_length?(headers : HTTP::Headers) : Bool
    valid_length?(headers)
  end
end

# The rule in plain words, written apart from the loop: no length at all, or
# one decimal length, repeated or not, with no transfer coding beside it.
private def length_allowed?(list_of_lengths : Array(String), has_coding : Bool) : Bool
  return true if list_of_lengths.empty?
  !has_coding && list_of_lengths.uniq.size == 1 && list_of_lengths.first.matches?(/\A[0-9]+\z/)
end

describe Amber::Server::RequestLoop do
  describe "#valid_length?" do
    it "checks a single decimal length without allocating a list of field lines" do
      processor = RequestLengthProbe.new { |_| }
      headers = HTTP::Headers{"Content-Length" => "0"}
      processor.accepts_length?(headers).should be_true
      expect_allocation_under(8_u64, "single request length") do
        processor.accepts_length?(headers)
      end
    end

    it "accepts no length at all, or up to three identical decimal fields without transfer coding" do
      processor = RequestLengthProbe.new { |_| }
      list_of_fields = {nil, "", "0", "00", "1", "9", "/", ":", "0,0", "+1", "1_0"}
      cases = 0_u16
      list_of_fields.each do |first|
        list_of_fields.each do |second|
          list_of_fields.each do |third|
            {false, true}.each do |has_coding|
              list_of_lengths = [first, second, third].compact
              headers = HTTP::Headers.new
              list_of_lengths.each_with_index do |length, index|
                headers.add(index == 1 ? "content-length" : "Content-Length", length)
              end
              headers.add("Transfer-Encoding", "chunked") if has_coding
              expected = length_allowed?(list_of_lengths, has_coding)
              unless processor.accepts_length?(headers) == expected
                fail "Rule: every Content-Length field holds the same decimal length, and no transfer coding stands beside it. " \
                     "Fields #{list_of_lengths}, transfer coding #{has_coding}: should be #{expected ? "accepted" : "refused"}"
              end
              cases += 1_u16
            end
          end
        end
      end
      cases.should eq 2_662_u16
    end
  end

  describe "#process" do
    it "dispatches equal zero fields and refuses an unequal or combined value before the action" do
      {
        {"", true},
        {"Content-Length: 0\r\n", true},
        {"Content-Length: 0\r\nContent-Length: 0\r\n", true},
        {"Content-Length: 0\r\nContent-Length: 0\r\nContent-Length: 0\r\n", true},
        {"Content-Length: 0\r\nContent-Length: 1\r\n", false},
        {"Content-Length: 0\r\nContent-Length: 1\r\nContent-Length: 0\r\n", false},
        {"Content-Length: 0\r\nContent-Length: 0\r\nContent-Length: 1\r\n", false},
        {"Content-Length: 0,0\r\n", false},
        {"Content-Length: 0\r\nTransfer-Encoding: chunked\r\n", false},
      }.each do |fields, accepted|
        calls = 0_u8
        processor = Amber::Server::RequestLoop.new { |_| calls += 1_u8 }
        output = IO::Memory.new
        processor.process(IO::Memory.new("POST / HTTP/1.1\r\nHost: example.org\r\n#{fields}\r\n"), output)
        if accepted
          calls.should eq 1_u8
          output.to_s.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
        else
          calls.should eq 0_u8
          output.to_s.should start_with("HTTP/1.1 400 Bad Request\r\n")
        end
      end
    end
  end
end
