require "../../spec_helper"

private def connection(value : String) : HTTP::Headers
  HTTP::Headers{"Upgrade" => "websocket", "Connection" => value}
end

private def context_for(headers : HTTP::Headers) : HTTP::Server::Context
  HTTP::Server::Context.new(HTTP::Request.new("GET", "/", headers), HTTP::Server::Response.new(IO::Memory.new))
end

# The heap bytes a block allocates over *runs* calls, apart from the collector's
# own bookkeeping. Subtracting a short header's figure from a long one's leaves
# only what the header's length costs: about zero for the in-place reader, which
# scans the header without copying it, and megabytes for the old path, which
# lowercased a copy of the whole header on every call. Allocation does not
# depend on the machine's load, so this reads the same idle or busy.
private def bytes_over(runs : Int32, &) : Int64
  yield
  GC.collect
  before = GC.stats.total_bytes
  runs.times { yield }
  (GC.stats.total_bytes - before).to_i64
end

# A short and a long Connection header, neither naming `upgrade`, so the reader
# scans all of each before answering false. The long one is long enough that
# copying it per call shows up as megabytes.
private def short_connection_header : HTTP::Headers
  connection("keep-alive")
end

private def long_connection_header : HTTP::Headers
  connection("keep-alive, " + "xupgrade," * 150)
end

describe Amber::Support::ConnectionHeader do
  describe ".lists?" do
    it "finds an option in any letter case, alone or in a list" do
      {"upgrade", "Upgrade", "keep-alive, Upgrade", "UPGRADE\t,keep-alive", ",, upgrade ,"}.each do |value|
        Amber::Support::ConnectionHeader.lists?(connection(value), "upgrade").should be_true
      end
    end

    it "finds an option on a later header line" do
      headers = HTTP::Headers.new
      headers.add("Connection", "keep-alive")
      headers.add("Connection", "Upgrade")
      Amber::Support::ConnectionHeader.lists?(headers, "upgrade").should be_true
    end

    it "compares each option whole" do
      {"", "keep-alive", "x-upgrade", "upgraded", "upgrade-later", "keep-alive upgrade"}.each do |value|
        Amber::Support::ConnectionHeader.lists?(connection(value), "upgrade").should be_false
      end
      Amber::Support::ConnectionHeader.lists?(HTTP::Headers.new, "upgrade").should be_false
    end
  end

  # The in-place reader scans the Connection header without copying it, so a long
  # header costs no more memory than a short one; the old path allocated a
  # lowercased copy of the whole header on every call.
  it "reads the Connection header in Context#websocket? without copying it" do
    short = context_for(short_connection_header)
    long = context_for(long_connection_header)
    short.websocket?.should be_false
    long.websocket?.should be_false
    extra = bytes_over(2_000) { long.websocket? } - bytes_over(2_000) { short.websocket? }
    extra.should be < 100_000_i64
  end

  it "reads the Connection header in the WebSocket handler without copying it" do
    handler = Amber::WebSockets::Server::Handler.new("/connection_header_alloc_spec") { }
    handler.next = ->(_context : HTTP::Server::Context) { }
    short = context_for(short_connection_header)
    long = context_for(long_connection_header)
    handler.call(short)
    handler.call(long)
    extra = bytes_over(2_000) { handler.call(long) } - bytes_over(2_000) { handler.call(short) }
    extra.should be < 100_000_i64
  end
end
