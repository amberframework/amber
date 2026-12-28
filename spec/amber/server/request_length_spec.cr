require "../../spec_helper"

# Exercises the loop's rule separately from the header arrays Crystal creates
# before Amber receives the request.
private class RequestLengthProbe < Amber::Server::RequestLoop
  # Checks the same field values as the connection's request loop.
  def accepts_length?(headers : HTTP::Headers) : Bool
    valid_length?(headers)
  end
end

describe Amber::Server::RequestLoop do
  it "checks a single decimal length without allocating a list of field lines" do
    processor = RequestLengthProbe.new { |_| }
    headers = HTTP::Headers{"Content-Length" => "0"}
    processor.accepts_length?(headers).should be_true
    expect_allocation_under(8_u64, "single request length") do
      processor.accepts_length?(headers)
    end
  end

  it "accepts only identical nonempty decimal fields in the absence of transfer coding" do
    processor = RequestLengthProbe.new { |_| }
    list_of_fields = {nil, "", "0", "00", "1", "9", "/", ":", "0,0", "+1", "1_0"}
    list_of_fields.each do |first|
      list_of_fields.each do |second|
        {false, true}.each do |has_coding|
          headers = HTTP::Headers.new
          headers.add("Content-Length", first) if first
          headers.add("content-length", second) if second
          headers.add("Transfer-Encoding", "chunked") if has_coding
          selected = first || second
          if selected
            same_length = second.nil? || selected == second
            expected = !has_coding && same_length && selected.matches?(/\A[0-9]+\z/)
            processor.accepts_length?(headers).should eq expected
          else
            processor.accepts_length?(headers).should be_true
          end
        end
      end
    end
  end

  it "dispatches equal zero fields and refuses an unequal or combined value before the action" do
    {
      {"", true},
      {"Content-Length: 0\r\n", true},
      {"Content-Length: 0\r\nContent-Length: 0\r\n", true},
      {"Content-Length: 0\r\nContent-Length: 1\r\n", false},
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
