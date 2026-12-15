require "../../spec_helper"

# RFC 9112 §§6.1, 6.3 item 7 and 7: how a handler's `Transfer-Encoding`
# list frames an HTTP/1.1 response (#1963). A final `chunked` coding is
# chunked with one last chunk, any other final coding is ended by closing
# the connection, and `chunked` before another coding is refused with a 500.
# The list is read by `Amber::Support::FieldList` (RFC 9110 §5.6): a quoted
# comma does not split a coding (#1992), and an element that is not a
# transfer coding, such as `gzip chunked`, is refused with the same 500 (#1993).
{% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
  # Runs a handler proc as an `HTTP::Handler`, for the deadline processor.
  private class TransferCodingSpecHandler
    include HTTP::Handler

    def initialize(@proc : HTTP::Handler::HandlerProc)
    end

    def call(context : HTTP::Server::Context) : Nil
      @proc.call(context)
    end
  end

  # How the first handler call writes its body.
  private enum TransferCodingSpecBody : UInt8
    # No body bytes.
    Empty
    # `xy` left in the buffer until `close`.
    Buffered
    # `xy` flushed before `close`.
    Flushed
  end

  # Serves two requests on one connection, the first with *coding* (and a
  # `Content-Length: 2` too when *with_length*), and returns the wire bytes
  # and the number of handler calls (2 when the connection was reused).
  private def serve_with_coding(coding : String, body : TransferCodingSpecBody, *, method : String = "GET",
                                with_length : Bool = false, slots : Bool, deadlines : Bool) : {String, UInt8}
    serve_first_request(method: method, slots: slots, deadlines: deadlines) do |response|
      response.content_length = 2_u8 if with_length
      response.headers["Transfer-Encoding"] = coding
      unless body.empty?
        response.print "xy"
        response.flush if body.flushed?
      end
      response.close
    end
  end

  # Serves two requests on one connection, running *handler* on the first
  # response only, and returns the wire bytes and the number of handler
  # calls (2 when the connection was reused).
  private def serve_first_request(*, method : String = "GET", slots : Bool, deadlines : Bool,
                                  &handler : HTTP::Server::Response ->) : {String, UInt8}
    input = IO::Memory.new("#{method} / HTTP/1.1\r\nHost: x\r\n\r\n#{method} /next HTTP/1.1\r\nHost: x\r\n\r\n")
    output = IO::Memory.new
    calls = 0_u8
    proc = HTTP::Handler::HandlerProc.new do |context|
      calls += 1_u8
      handler.call(context.response) if calls == 1_u8
    end
    pool = slots ? Amber::Server::RequestSlotPool.new(1, 4096) : nil
    reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
    processor = deadlines ? Amber::Server::RequestProcessorWithDeadlines.new(TransferCodingSpecHandler.new(proc), reaper, pool) : Amber::Server::RequestLoop.new(proc, pool)
    processor.process(input, output)
    pool.all_slots_free?.should be_true if pool
    {output.to_s, calls}
  end

  private TRANSFER_CODING_NEXT_RESPONSE = "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
  private TRANSFER_CODING_REFUSAL       = "HTTP/1.1 500 Internal Server Error\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"

  describe "RFC 9112 §§6.1, 6.3 and 7 response Transfer-Encoding lists" do
    {false, true}.each do |slots|
      {false, true}.each do |deadlines|
        context "with request slots #{slots ? "on" : "off"} and deadlines #{deadlines ? "on" : "off"}" do
          TransferCodingSpecBody.each do |body|
            context "at the boundary: chunked is the final coding, with a #{body} body" do
              {
                {"chunked", false},
                {"gzip, chunked", false},
                {"gzip ,\tCHUNKED", false},
                {"gzip,chunked", false},
                {"gzip, , chunked", false},
                {"gzip, chunked;x=1", false},
                {"gzip, chunked", true},
                {"chunked;x=\"a,b\"", false},
                {"gzip;q=\"1,2\", chunked", false},
                {"chunked;x=\"a\\\",b\"", false},
                {"GZIP, Chunked", false},
                {"chunked;x=\"\"", false},
                {"chunked;x=\"a\"", false},
                {"chunked ;x=1", false},
                {"chunked ; x = 1", false},
              }.each do |coding, with_length|
                it "chunks a #{body} body with one last chunk for #{coding.inspect}#{with_length ? " and a length" : ""}, and reuses the connection" do
                  wire, calls = serve_with_coding(coding, body, with_length: with_length, slots: slots, deadlines: deadlines)
                  chunks = body.empty? ? "" : "2\r\nxy\r\n"
                  wire.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nTransfer-Encoding: #{coding}\r\n\r\n#{chunks}0\r\n\r\n" + TRANSFER_CODING_NEXT_RESPONSE
                  calls.should eq 2_u8
                end
              end
            end

            context "at the boundary: the final coding is not chunked, with a #{body} body" do
              {
                {"gzip", false},
                {"GZIP", false},
                {"gzip, chunkedx", false},
                {"gzip", true},
                {"x-gzip_1.0~", false},
              }.each do |coding, with_length|
                it "ends a #{body} body by closing for #{coding.inspect}#{with_length ? " and a length" : ""}" do
                  wire, calls = serve_with_coding(coding, body, with_length: with_length, slots: slots, deadlines: deadlines)
                  content = body.empty? ? "" : "xy"
                  wire.should eq "HTTP/1.1 200 OK\r\nConnection: close\r\nTransfer-Encoding: #{coding}\r\n\r\n#{content}"
                  calls.should eq 1_u8
                end
              end
            end

            context "just past the boundary: chunked before another coding, or no coding, with a #{body} body" do
              {"chunked, gzip", "Chunked,gzip", "chunked, chunked", "gzip, chunked, chunked", "", ",", " ", "gzip, ;x=1",
               "chunked;x=\"a,b\", gzip"}.each do |coding|
                it "refuses #{coding.inspect} with a #{body} body before any handler byte and closes" do
                  wire, calls = serve_with_coding(coding, body, slots: slots, deadlines: deadlines)
                  wire.should eq TRANSFER_CODING_REFUSAL
                  calls.should eq 1_u8
                end
              end
            end

            context "just past the boundary: an element that is not a transfer coding, with a #{body} body" do
              {"chunked;x=\"a", "chunked;x=\"a\\\"", "gzip chunked", "gzip@", "gz\"ip", "gz\"ip\"", "gz\u00EDp", "chunked;x=",
               "chunked;x=a b", "chunked;=1", "chunked;x", "chunked;", "chunked;;x=1"}.each do |coding|
                it "refuses #{coding.inspect} with a #{body} body before any handler byte and closes" do
                  wire, calls = serve_with_coding(coding, body, slots: slots, deadlines: deadlines)
                  wire.should eq TRANSFER_CODING_REFUSAL
                  calls.should eq 1_u8
                end
              end
            end

            it "sends HEAD headers for gzip with a #{body} body and reuses the connection" do
              wire, calls = serve_with_coding("gzip", body, method: "HEAD", slots: slots, deadlines: deadlines)
              head = "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nTransfer-Encoding: gzip\r\n\r\n"
              wire.should start_with head
              wire.should eq head + TRANSFER_CODING_NEXT_RESPONSE
              calls.should eq 2_u8
            end
          end

          context "at the boundary: the framing decided when the headers are committed" do
            it "keeps the chunk framing decided at commit when the handler changes the coding afterward" do
              wire, calls = serve_first_request(slots: slots, deadlines: deadlines) do |response|
                response.headers["Transfer-Encoding"] = "gzip, chunked"
                response.print "xy"
                response.flush
                response.headers["Transfer-Encoding"] = "gzip"
                response.print "z"
                response.close
              end
              wire.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nTransfer-Encoding: gzip, chunked\r\n\r\n2\r\nxy\r\n1\r\nz\r\n0\r\n\r\n" + TRANSFER_CODING_NEXT_RESPONSE
              calls.should eq 2_u8
            end

            it "keeps the close-delimited framing decided at commit when the handler sets chunked afterward" do
              wire, calls = serve_first_request(slots: slots, deadlines: deadlines) do |response|
                response.headers["Transfer-Encoding"] = "gzip"
                response.print "xy"
                response.flush
                response.headers["Transfer-Encoding"] = "chunked"
                response.print "z"
                response.close
              end
              wire.should eq "HTTP/1.1 200 OK\r\nConnection: close\r\nTransfer-Encoding: gzip\r\n\r\nxyz"
              calls.should eq 1_u8
            end
          end

          # A coding frames the body, so the handler's Content-Length is
          # dropped and never bounds it (RFC 9112 §6.2).
          context "just past the boundary: a coding beside a Content-Length shorter than the body" do
            {
              {"gzip", "Connection: close\r\nTransfer-Encoding: gzip\r\n\r\nxy", 1_u8},
              {"gzip, chunked", "Connection: keep-alive\r\nTransfer-Encoding: gzip, chunked\r\n\r\n2\r\nxy\r\n0\r\n\r\n" + TRANSFER_CODING_NEXT_RESPONSE, 2_u8},
            }.each do |coding, framed, expected_calls|
              it "sends the whole flushed body for #{coding.inspect} and Content-Length: 1 without refusing a byte" do
                refusal : Amber::Server::ResponseLengthExceeded? = nil
                wire, calls = serve_first_request(slots: slots, deadlines: deadlines) do |response|
                  response.content_length = 1_u8
                  response.headers["Transfer-Encoding"] = coding
                  response.print "xy"
                  begin
                    response.flush
                    response.close
                  rescue error : Amber::Server::ResponseLengthExceeded
                    refusal = error
                  end
                end
                refusal.should be_nil
                wire.should eq "HTTP/1.1 200 OK\r\n" + framed
                calls.should eq expected_calls
              end
            end
          end
        end
      end
    end
  end
{% end %}
