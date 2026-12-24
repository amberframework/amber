require "../../../spec_helper"

# Lets a spec see whether the client keeps an idle HTTP/1.1 session.
class Amber::HTTP2::Client
  def spec_has_an_idle_session? : Bool
    @connection_lock.synchronize { !@list_of_idle_sessions.empty? }
  end
end

private MALFORMED_SECTION       = "The HTTP/1.1 response's header section is malformed"
private UNSUPPORTED_CODING      = "The HTTP/1.1 response's transfer coding is not supported"
private CLOSED_INSIDE_THE_HEAD  = "The server closed the HTTP/1.1 connection before its response's header section ended"
private CLOSED_BEFORE_AN_ANSWER = "The server closed the HTTP/1.1 connection before it answered"
private CLOSED_INSIDE_THE_LINE  = "The server closed the HTTP/1.1 connection before its response's status line ended"
private CLOSED_AFTER_AN_INTERIM = "The server closed the HTTP/1.1 connection after an interim response and before its final response"
private SHUT_DOWN_BY_THE_CLIENT = "The HTTP/1.1 connection was shut down by this client while the response head was read"
private INVALID_CONTENT_LENGTH  = "The HTTP/1.1 response's Content-Length is invalid"

# `HTTP::MAX_HEADERS_SIZE`, the bytes of header fields the parser accepts,
# as it counts them.
private HEADER_SECTION_LIMIT = 16_384_u16

# The longest header section the parser reads: 8,190 fields `a:` and one
# field `ab:`, each line in a read of its own bytes, so that every line
# counts without its CR and LF (16,383 counted bytes, and one kept for the
# line end of the last field).
private LARGEST_SECTION_BYTESIZE = 32_765_u16

# The field after the padding field; `ok` is the body.
private LENGTH_FIELD = "Content-Length: 2\r\n"

# The server's side of a connection as a list of pieces: each read or peek
# sees the bytes of one piece, so a spec decides where the reads split.
# After the last piece the input is at its end. Writes are counted and
# dropped.
private class PiecewiseIO < IO
  getter count_of_bytes_written = 0_u32
  # The session a read shuts down when it finds the end of the input, as
  # `Client#close` does from another fiber while the head is read.
  property session_shut_down_at_the_end : Amber::HTTP2::Client::HTTP1Session? = nil
  @piece = Bytes.empty

  def initialize(@list_of_pieces : Array(Bytes))
  end

  def peek : Bytes
    @piece = @list_of_pieces.shift? || Bytes.empty if @piece.empty?
    if @piece.empty? && (session = @session_shut_down_at_the_end)
      session.shut_down
    end
    @piece
  end

  def read(slice : Bytes) : Int32
    count = Math.min(peek.size, slice.size)
    @piece[0, count].copy_to(slice)
    @piece += count
    count
  end

  def write(slice : Bytes) : Nil
    @count_of_bytes_written += slice.size
  end
end

# The server's side of a connection that lends no buffer: `peek` returns
# nil, as `IO#peek` does, so every byte is taken with `read`.
private class UnbufferedIO < IO
  def initialize(raw : String)
    @bytes = raw.to_slice
  end

  def read(slice : Bytes) : Int32
    count = Math.min(@bytes.size, slice.size)
    @bytes[0, count].copy_to(slice)
    @bytes += count
    count
  end

  def write(slice : Bytes) : Nil
  end
end

# A header section that ends in a padding field: *padding* letters in
# `X-Big`, after `Content-Length: 2`.
private def head_padded_with(padding : UInt16) : String
  "HTTP/1.1 200 OK\r\n#{LENGTH_FIELD}X-Big: #{"a" * padding}\r\n\r\n"
end

# The padding that makes both fields of `head_padded_with` take
# *section_bytesize* bytes, both line ends included.
private def padding_for(section_bytesize : UInt16) : UInt16
  section_bytesize - LENGTH_FIELD.bytesize - "X-Big: \r\n".bytesize
end

# A final head of *count* fields `a:` and then the fields in
# *list_of_last_lines*, with the body `ok` to the end of the connection.
private def head_of_short_fields(count : UInt16, *list_of_last_lines : String) : String
  "HTTP/1.1 200 OK\r\n#{"a:\r\n" * count}#{list_of_last_lines.join}\r\nok"
end

# The header line `X-Value: a<bytes>b`, ended by CR and LF.
private def value_line_holding(list_of_bytes : Bytes) : String
  String.build do |io|
    io << "X-Value: a"
    io.write(list_of_bytes)
    io << "b\r\n"
  end
end

# Yields a session whose server answers with *list_of_pieces*.
private def with_session_over(list_of_pieces : Array(Bytes), & : Amber::HTTP2::Client::HTTP1Session ->) : Nil
  with_session_over(PiecewiseIO.new(list_of_pieces)) { |session| yield session }
end

# Yields a session whose server's side is *io*. The TCP connection under
# it is a loopback one that carries nothing.
private def with_session_over(io : IO, & : Amber::HTTP2::Client::HTTP1Session ->) : Nil
  server = TCPServer.new("127.0.0.1", 0)
  tcp_socket = Amber::HTTP2::Client::UpstreamSocket.new("127.0.0.1", server.local_address.port)
  peer = server.accept
  session = Amber::HTTP2::Client::HTTP1Session.new(io, tcp_socket, 0, 1.second)
  begin
    yield session
  ensure
    session.close
    peer.close
    server.close
  end
end

private def send_get(session : Amber::HTTP2::Client::HTTP1Session) : HTTP::Client::Response
  session.send_request(HTTP::Request.new("GET", "/"), Amber::HTTP2::Client::RequestClock.new(1.second, nil), can_send_body_again: true)
end

private def in_one_piece(raw : String) : Array(Bytes)
  [raw.to_slice]
end

private def byte_by_byte(raw : String) : Array(Bytes)
  Array(Bytes).new(raw.bytesize) { |index| raw.to_slice[index, 1] }
end

# Expects the head in *raw* to be refused with exactly *message*, the
# session closed, whether it arrives in one piece or a byte at a time.
private def expect_refusal(raw : String, error_class : Amber::HTTP2::Client::Error.class, message : String) : Nil
  {in_one_piece(raw), byte_by_byte(raw)}.each do |list_of_pieces|
    with_session_over(list_of_pieces) do |session|
      error = expect_raises(Amber::HTTP2::Client::Error, message) { send_get(session) }
      error.class.should eq error_class
      error.message.should eq message
      session.usable?.should be_false
    end
  end
end

# A loopback server: the first connection answers its first request with
# *first_answer*, and closes after it when *closes_after_it*; every other
# request gets a 200 with the body `ok`.
private class FirstAnswerServer
  getter accepted_count = Atomic(UInt8).new(0_u8)
  # Holds one value once the first answer is written and flushed.
  getter first_answer_sent = Channel(Nil).new(1)

  def initialize(@first_answer : String, @closes_after_it : Bool)
    @server = TCPServer.new("127.0.0.1", 0)
    spawn(name: "final header section spec server") { accept_connections }
  end

  def port : Int32
    @server.local_address.port
  end

  def close : Nil
    @server.close
  end

  private def accept_connections : Nil
    while socket = @server.accept?
      answer_requests(socket, is_the_first: @accepted_count.add(1_u8) == 0)
    end
  rescue IO::Error
    # The spec closed the server.
  end

  private def answer_requests(socket : TCPSocket, *, is_the_first : Bool) : Nil
    spawn(name: "final header section spec connection") do
      answers_first = is_the_first
      while HTTP::Request.from_io(socket).is_a?(HTTP::Request)
        socket << (answers_first ? @first_answer : "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
        socket.flush
        @first_answer_sent.send(nil) if answers_first
        break if answers_first && @closes_after_it
        answers_first = false
      end
    rescue IO::Error
      # The client closed the connection.
    ensure
      socket.close
    end
  end
end

# Yields a client and the server it talks to. The block has no types: with
# `& : Amber::HTTP2::Client, FirstAnswerServer ->`, Crystal 1.22.1 stops
# with "BUG: trying to downcast" at a `client.get` that takes a block.
private def with_client_of(first_answer : String, *, closes_after_it : Bool = false, &) : Nil
  server = FirstAnswerServer.new(first_answer, closes_after_it)
  client = Amber::HTTP2::Client.new("127.0.0.1", server.port)
  begin
    yield client, server
  ensure
    client.close
    server.close
  end
end

describe Amber::HTTP2::Client::HTTP1Session do
  describe "a final response's header section" do
    context "at the boundary: no field at all" do
      it "is read" do
        {in_one_piece("HTTP/1.1 200 OK\r\n\r\nok"), byte_by_byte("HTTP/1.1 200 OK\r\n\r\nok")}.each do |list_of_pieces|
          with_session_over(list_of_pieces) do |session|
            response = send_get(session)
            response.headers.should be_empty
            response.body_io.gets_to_end.should eq "ok"
          end
        end
      end
    end

    context "at the boundary: 16,384 bytes of fields, line ends included" do
      it "is read, and the next request uses the same connection" do
        head = head_padded_with(padding_for(HEADER_SECTION_LIMIT))
        with_client_of(head + "ok") do |client, server|
          response = client.get("/")
          response.status_code.should eq 200
          response.body.should eq "ok"
          response.headers["X-Big"].bytesize.should eq padding_for(HEADER_SECTION_LIMIT)
          client.get("/next").body.should eq "ok"
          server.accepted_count.get.should eq 1
        end
      end

      it "is read in one piece" do
        with_session_over(in_one_piece(head_padded_with(padding_for(HEADER_SECTION_LIMIT)) + "ok")) do |session|
          send_get(session).body_io.gets_to_end.should eq "ok"
          session.usable?.should be_true
        end
      end

      # A line that no single read holds whole is counted without its line
      # end, and one byte is kept for it, so the limit is three bytes later.
      it "is read a byte at a time up to 16,387 bytes" do
        with_session_over(byte_by_byte(head_padded_with(padding_for(HEADER_SECTION_LIMIT + 3)) + "ok")) do |session|
          send_get(session).body_io.gets_to_end.should eq "ok"
          session.usable?.should be_true
        end
      end
    end

    context "just past the boundary: one byte more" do
      it "raises InvalidResponseError for 16,385 bytes in one piece" do
        with_session_over(in_one_piece(head_padded_with(padding_for(HEADER_SECTION_LIMIT + 1)) + "ok")) do |session|
          expect_raises(Amber::HTTP2::Client::InvalidResponseError, MALFORMED_SECTION) { send_get(session) }
          session.usable?.should be_false
        end
      end

      it "raises InvalidResponseError for 16,388 bytes a byte at a time" do
        with_session_over(byte_by_byte(head_padded_with(padding_for(HEADER_SECTION_LIMIT + 4)) + "ok")) do |session|
          expect_raises(Amber::HTTP2::Client::InvalidResponseError, MALFORMED_SECTION) { send_get(session) }
          session.usable?.should be_false
        end
      end
    end

    context "at the boundary: the limit as the parser counts it" do
      it "refuses 16,384 bytes in one piece when the CR and the LF of the empty line come in separate reads" do
        head = head_padded_with(padding_for(HEADER_SECTION_LIMIT))
        list_of_pieces = [head.to_slice[0, head.bytesize - 2], "\r".to_slice, "\nok".to_slice]
        with_session_over(list_of_pieces) do |session|
          error = expect_raises(Amber::HTTP2::Client::InvalidResponseError, MALFORMED_SECTION) { send_get(session) }
          error.message.should eq MALFORMED_SECTION
          session.usable?.should be_false
        end
      end

      it "reads 32,765 bytes of fields a byte at a time, the longest section it takes" do
        head = head_of_short_fields(8_190_u16, "ab:\r\n")
        (head.bytesize - "HTTP/1.1 200 OK\r\n".bytesize - "\r\nok".bytesize).should eq LARGEST_SECTION_BYTESIZE
        with_session_over(byte_by_byte(head)) do |session|
          response = send_get(session)
          response.headers.get("a").size.should eq 8_190
          response.headers["ab"].should eq ""
          response.body_io.gets_to_end.should eq "ok"
        end
      end

      it "raises InvalidResponseError for 32,766 bytes of fields a byte at a time" do
        {head_of_short_fields(8_190_u16, "abc:\r\n"), head_of_short_fields(8_189_u16, "ab:\r\n", "ab:\r\n")}.each do |head|
          (head.bytesize - "HTTP/1.1 200 OK\r\n".bytesize - "\r\nok".bytesize).should eq LARGEST_SECTION_BYTESIZE + 1
          with_session_over(byte_by_byte(head)) do |session|
            error = expect_raises(Amber::HTTP2::Client::InvalidResponseError, MALFORMED_SECTION) { send_get(session) }
            error.message.should eq MALFORMED_SECTION
            session.usable?.should be_false
          end
        end
      end
    end

    it "accepts a token field name, the neighbor of the refused ones" do
      with_session_over(in_one_piece("HTTP/1.1 200 OK\r\nBad-Header: x\r\n#{LENGTH_FIELD}\r\nok")) do |session|
        send_get(session).headers["Bad-Header"].should eq "x"
      end
    end

    {
      "a space in a field name"          => "Bad Header: x\r\n",
      "a line without a colon"           => "NoColon\r\n",
      "a line with an empty field name"  => ": x\r\n",
      "a space before the colon"         => "Bad-Header : x\r\n",
      "an HTAB before the colon"         => "Bad-Header\t: x\r\n",
      "a non-ASCII byte in a field name" => "X-Näme: x\r\n",
      "a line folded onto the next"      => "X-Value: a\r\n b\r\n",
      # The byte classes of a field value (RFC 9110 section 5.5), each at
      # both of its edges. NUL and the C0 controls, but for HTAB:
      "a NUL byte (0x00) in a field value"              => value_line_holding(Bytes[0x00]),
      "the first C0 control (0x01) in a field value"    => value_line_holding(Bytes[0x01]),
      "the control before HTAB (0x08) in a field value" => value_line_holding(Bytes[0x08]),
      "the control after LF (0x0B) in a field value"    => value_line_holding(Bytes[0x0B]),
      "the control before CR (0x0C) in a field value"   => value_line_holding(Bytes[0x0C]),
      "a bare CR (0x0D) in a field value"               => value_line_holding(Bytes[0x0D]),
      "the control after CR (0x0E) in a field value"    => value_line_holding(Bytes[0x0E]),
      "the last C0 control (0x1F) in a field value"     => value_line_holding(Bytes[0x1F]),
      "DEL (0x7F) in a field value"                     => value_line_holding(Bytes[0x7F]),
    }.each do |description, line|
      it "raises InvalidResponseError for #{description}" do
        expect_refusal("HTTP/1.1 200 OK\r\n#{line}#{LENGTH_FIELD}\r\nok", Amber::HTTP2::Client::InvalidResponseError, MALFORMED_SECTION)
      end
    end

    {
      "HTAB (0x09), between the refused 0x08 and LF"         => Bytes[0x09],
      "a space (0x20), the byte after the last C0 control"   => Bytes[0x20],
      "a tilde (0x7E), the byte before DEL"                  => Bytes[0x7E],
      "the first obs-text byte (0x80), invalid UTF-8"        => Bytes[0x80],
      "the last obs-text byte (0xFF), invalid UTF-8"         => Bytes[0xFF],
      "a lone 0xE9, a UTF-8 lead byte without its tail"      => Bytes[0xE9],
      "the first C1 control (U+0080) in UTF-8"               => Bytes[0xC2, 0x80],
      "the C1 control NEL (U+0085) in UTF-8"                 => Bytes[0xC2, 0x85],
      "the last C1 control (U+009F) in UTF-8"                => Bytes[0xC2, 0x9F],
      "U+00A0 in UTF-8, the character after the C1 controls" => Bytes[0xC2, 0xA0],
    }.each do |description, list_of_bytes|
      it "reads a field value that holds #{description}, byte for byte" do
        line = value_line_holding(list_of_bytes)
        head = "HTTP/1.1 200 OK\r\n#{line}#{LENGTH_FIELD}\r\nok"
        {in_one_piece(head), byte_by_byte(head)}.each do |list_of_pieces|
          with_session_over(list_of_pieces) do |session|
            response = send_get(session)
            response.headers["X-Value"].to_slice.to_a.should eq [0x61_u8] + list_of_bytes.to_a + [0x62_u8]
            response.body_io.gets_to_end.should eq "ok"
          end
        end
      end
    end

    it "reads lines that end in a bare LF" do
      head = "HTTP/1.1 200 OK\nX-Value: a\n#{LENGTH_FIELD.chomp}\n\nok"
      {in_one_piece(head), byte_by_byte(head)}.each do |list_of_pieces|
        with_session_over(list_of_pieces) do |session|
          response = send_get(session)
          response.headers["X-Value"].should eq "a"
          response.body_io.gets_to_end.should eq "ok"
        end
      end
    end

    it "raises InvalidResponseError for a complete malformed line the server closes after" do
      expect_refusal("HTTP/1.1 200 OK\r\nNoColon\r\n", Amber::HTTP2::Client::InvalidResponseError, MALFORMED_SECTION)
    end

    # The value as sent, and the field value the caller reads: the spaces and
    # tabs around it are no part of it (RFC 9110 section 5.5).
    {
      "chunked"       => "chunked",
      "Chunked"       => "Chunked",
      "CHUNKED"       => "CHUNKED",
      "chunked "      => "chunked",
      "chunked\t"     => "chunked",
      "chunked \t \t" => "chunked",
      "Chunked "      => "Chunked",
      " \tchunked"    => "chunked",
    }.each do |sent, coding|
      it "decodes the transfer coding sent as #{sent.inspect}, and keeps the session" do
        head = "HTTP/1.1 200 OK\r\nTransfer-Encoding: #{sent}\r\n\r\n2\r\nok\r\n0\r\n\r\n"
        {in_one_piece(head), byte_by_byte(head)}.each do |list_of_pieces|
          with_session_over(list_of_pieces) do |session|
            response = send_get(session)
            response.headers["Transfer-Encoding"].should eq coding
            response.body_io.gets_to_end.should eq "ok"
            session.usable?.should be_true
          end
        end
      end
    end

    {"gzip", "gzip ", "gzip, chunked", "chunke", "chunkedx", "chunked x", "chunked, chunked", "chunked;q=1", "\"chunked\""}.each do |coding|
      it "raises InvalidResponseError for the transfer coding sent as #{coding.inspect}, which it cannot decode" do
        expect_refusal("HTTP/1.1 200 OK\r\nTransfer-Encoding: #{coding}\r\n\r\n2\r\nok\r\n0\r\n\r\n", Amber::HTTP2::Client::InvalidResponseError, UNSUPPORTED_CODING)
      end
    end

    it "raises InvalidResponseError for an empty Transfer-Encoding, which lists no coding and so does not end in chunked" do
      expect_refusal("HTTP/1.1 200 OK\r\nTransfer-Encoding:\r\n#{LENGTH_FIELD}\r\nok", Amber::HTTP2::Client::InvalidResponseError, UNSUPPORTED_CODING)
    end

    it "raises InvalidResponseError for a Transfer-Encoding of spaces and tabs only, which is the empty value" do
      expect_refusal("HTTP/1.1 200 OK\r\nTransfer-Encoding: \t \t\r\n#{LENGTH_FIELD}\r\nok", Amber::HTTP2::Client::InvalidResponseError, UNSUPPORTED_CODING)
    end

    {
      "followed by a space and a tab"        => "Content-Length: 2 \t\r\n",
      "sent twice, once followed by a space" => "Content-Length: 2\r\nContent-Length: 2 \r\n",
      "between tabs and spaces"              => "Content-Length: \t 2\t \r\n",
    }.each do |description, fields|
      it "reads the two bytes of a Content-Length of 2 #{description}, and keeps the session" do
        head = "HTTP/1.1 200 OK\r\n#{fields}\r\nok"
        {in_one_piece(head), byte_by_byte(head)}.each do |list_of_pieces|
          with_session_over(list_of_pieces) do |session|
            response = send_get(session)
            response.headers.get("Content-Length").uniq.should eq ["2"]
            response.body_io.gets_to_end.should eq "ok"
            session.usable?.should be_true
          end
        end
      end
    end

    {
      "2 x, one step outside a number between spaces"           => "Content-Length: 2 x\r\n",
      "that is empty"                                           => "Content-Length:\r\n",
      "+2, a number with a sign"                                => "Content-Length: +2\r\n",
      "-1, one step below 0"                                    => "Content-Length: -1\r\n",
      "0x2, a number that is not decimal"                       => "Content-Length: 0x2\r\n",
      "2_0, digits around an underscore"                        => "Content-Length: 2_0\r\n",
      "2, 2, a list in one field"                               => "Content-Length: 2, 2\r\n",
      "18446744073709551616, one step above the largest UInt64" => "Content-Length: 18446744073709551616\r\n",
      "sent twice, as 2 and as 3"                               => "Content-Length: 2\r\nContent-Length: 3\r\n",
    }.each do |description, fields|
      it "raises InvalidResponseError for the Content-Length #{description}" do
        expect_refusal("HTTP/1.1 200 OK\r\n#{fields}\r\nok", Amber::HTTP2::Client::InvalidResponseError, INVALID_CONTENT_LENGTH)
      end
    end

    it "reads no byte of a body for the Content-Length 0, the smallest, and keeps the session" do
      head = "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n"
      {in_one_piece(head), byte_by_byte(head)}.each do |list_of_pieces|
        with_session_over(list_of_pieces) do |session|
          send_get(session).body_io.gets_to_end.should eq ""
          session.usable?.should be_true
        end
      end
    end

    it "takes the head with the Content-Length 18446744073709551615, the largest UInt64" do
      head = "HTTP/1.1 200 OK\r\nContent-Length: 18446744073709551615\r\n\r\nok"
      {in_one_piece(head), byte_by_byte(head)}.each do |list_of_pieces|
        with_session_over(list_of_pieces) do |session|
          send_get(session).headers["Content-Length"].should eq "18446744073709551615"
          session.usable?.should be_true
        end
      end
    end

    {"close ", "close\t", " \tClose \t"}.each do |sent|
      it "keeps no idle session after Connection sent as #{sent.inspect}, and answers the next request on a new connection" do
        with_client_of("HTTP/1.1 200 OK\r\nConnection: #{sent}\r\n#{LENGTH_FIELD}\r\nok") do |client, server|
          client.get("/").body.should eq "ok"
          client.spec_has_an_idle_session?.should be_false
          client.get("/next").body.should eq "ok"
          server.accepted_count.get.should eq 2
        end
      end
    end

    it "keeps the idle session after Connection: keep-alive followed by a space, and answers the next request on the same connection" do
      with_client_of("HTTP/1.1 200 OK\r\nConnection: keep-alive \r\n#{LENGTH_FIELD}\r\nok") do |client, server|
        client.get("/").body.should eq "ok"
        client.spec_has_an_idle_session?.should be_true
        client.get("/next").body.should eq "ok"
        server.accepted_count.get.should eq 1
      end
    end

    it "writes nothing to the server while it reads the body of a response that carries Expect: 100-continue" do
      io = PiecewiseIO.new(in_one_piece("HTTP/1.1 200 OK\r\nExpect: 100-continue\r\n#{LENGTH_FIELD}\r\nok"))
      with_session_over(io) do |session|
        response = send_get(session)
        count_of_request_bytes = io.count_of_bytes_written
        response.body_io.gets_to_end.should eq "ok"
        io.count_of_bytes_written.should eq count_of_request_bytes
      end
    end

    it "reads a HEAD response's header section whatever its transfer coding, as it has no body" do
      with_session_over(in_one_piece("HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip\r\n\r\n")) do |session|
        response = session.send_request(HTTP::Request.new("HEAD", "/"), Amber::HTTP2::Client::RequestClock.new(1.second, nil), can_send_body_again: true)
        response.headers["Transfer-Encoding"].should eq "gzip"
        response.body_io?.should be_nil
      end
    end

    {
      "Bad Header" => "Bad Header: x\r\n",
      "NoColon"    => "NoColon\r\n",
      "X-Big"      => "X-Big: #{"a" * 16_384}\r\n",
    }.each do |description, line|
      it "gives the caller no body for #{description}, keeps no idle session, and answers the next request on a new connection" do
        with_client_of("HTTP/1.1 200 OK\r\n#{line}#{LENGTH_FIELD}\r\nok") do |client, server|
          block_runs = 0_u8
          expect_raises(Amber::HTTP2::Client::InvalidResponseError, MALFORMED_SECTION) do
            client.get("/") { block_runs += 1_u8 }
          end
          block_runs.should eq 0
          client.spec_has_an_idle_session?.should be_false
          client.get("/next").body.should eq "ok"
          server.accepted_count.get.should eq 2
        end
      end
    end

    context "at the boundary: the server closes the connection inside the head" do
      {
        "after the status line"              => "HTTP/1.1 200 OK\r\n",
        "between two fields"                 => "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n",
        "inside a field name"                => "HTTP/1.1 200 OK\r\nContent-Le",
        "inside a field with a refused name" => "HTTP/1.1 200 OK\r\nBad Header: x",
        "inside a field value"               => "HTTP/1.1 200 OK\r\nContent-Length: 2",
        "inside the line end of the head"    => "HTTP/1.1 200 OK\r\nContent-Length: 2\r",
      }.each do |description, raw|
        it "raises ConnectionLostError #{description}" do
          expect_refusal(raw, Amber::HTTP2::Client::ConnectionLostError, CLOSED_INSIDE_THE_HEAD)
        end
      end
    end

    context "the server closes the connection inside the status line" do
      {
        "after one byte"                   => "H",
        "after the version"                => "HTTP/1.1",
        "in the middle of the status"      => "HTTP/1.1 2",
        "before the line end"              => "HTTP/1.1 200 OK",
        "between the CR and the LF"        => "HTTP/1.1 200 OK\r",
        "in the line after an interim one" => "HTTP/1.1 103 Early Hints\r\n\r\nHTTP/1.1 2",
      }.each do |description, raw|
        it "raises ConnectionLostError #{description}" do
          expect_refusal(raw, Amber::HTTP2::Client::ConnectionLostError, CLOSED_INSIDE_THE_LINE)
        end
      end
    end

    context "the server closes the connection after a complete interim response" do
      {
        "after a 100 with no field" => "HTTP/1.1 100 Continue\r\n\r\n",
        "after a 103 with a field"  => "HTTP/1.1 103 Early Hints\r\nLink: </a.css>\r\n\r\n",
        "after five 103 responses"  => "HTTP/1.1 103 Early Hints\r\n\r\n" * 5,
      }.each do |description, raw|
        it "raises ConnectionLostError #{description}" do
          expect_refusal(raw, Amber::HTTP2::Client::ConnectionLostError, CLOSED_AFTER_AN_INTERIM)
        end
      end
    end

    context "the client is closed while the head is read" do
      {
        "before any byte"           => {"", CLOSED_BEFORE_AN_ANSWER},
        "inside the status line"    => {"HTTP/1.1 2", CLOSED_INSIDE_THE_LINE},
        "after an interim response" => {"HTTP/1.1 103 Early Hints\r\n\r\n", CLOSED_AFTER_AN_INTERIM},
        "inside the header section" => {"HTTP/1.1 200 OK\r\nContent-Le", CLOSED_INSIDE_THE_HEAD},
      }.each do |description, (raw, message_of_a_server_close)|
        it "raises ConnectionLostError that names the client, #{description}" do
          io = PiecewiseIO.new(in_one_piece(raw))
          with_session_over(io) do |session|
            io.session_shut_down_at_the_end = session
            error = expect_raises(Amber::HTTP2::Client::ConnectionLostError, SHUT_DOWN_BY_THE_CLIENT) { send_get(session) }
            error.class.should eq Amber::HTTP2::Client::ConnectionLostError
            error.message.should eq SHUT_DOWN_BY_THE_CLIENT
            error.message.should_not eq message_of_a_server_close
          end
        end
      end
    end

    context "the caller abandons the request while the head is read" do
      it "raises AbandonedError whose cause is the ConnectionLostError that names this client's shutdown" do
        with_client_of("HTTP/1.1 200 OK\r\nContent-Le") do |client, server|
          abandon = Channel(Nil).new
          outcome = Channel(Exception?).new(1)
          spawn(name: "final header section spec abandoned request") do
            client.exec(HTTP::Request.new("GET", "/"), abandon: abandon)
            outcome.send(nil)
          rescue error
            outcome.send(error)
          end
          select
          when server.first_answer_sent.receive
          when timeout(5.seconds)
            fail "the server did not send its part of a head within 5 seconds"
          end
          abandon.close
          error = select
          when received = outcome.receive
            received
          when timeout(5.seconds)
            fail "the abandoned request did not end within 5 seconds"
          end
          error.class.should eq Amber::HTTP2::Client::AbandonedError
          error.try(&.message).should eq "GET / was abandoned by its caller"
          cause = error.try(&.cause)
          cause.class.should eq Amber::HTTP2::Client::ConnectionLostError
          cause.try(&.message).should eq SHUT_DOWN_BY_THE_CLIENT
          client.spec_has_an_idle_session?.should be_false
        end
      end

      it "raises UnusableConnectionError and writes nothing for a session shut down before the request is sent, as for a request abandoned before it took the session" do
        io = PiecewiseIO.new(in_one_piece("HTTP/1.1 200 OK\r\n#{LENGTH_FIELD}\r\nok"))
        with_session_over(io) do |session|
          session.shut_down
          error = expect_raises(Amber::HTTP2::Client::UnusableConnectionError, "The HTTP/1.1 connection is closed") { send_get(session) }
          error.class.should eq Amber::HTTP2::Client::UnusableConnectionError
          error.message.should eq "The HTTP/1.1 connection is closed"
          io.count_of_bytes_written.should eq 0
        end
      end
    end

    context "a server whose socket lends no buffer, so the head is read with IO#read" do
      it "raises ConnectionLostError for a close inside the header section" do
        with_session_over(UnbufferedIO.new("HTTP/1.1 200 OK\r\nContent-Le")) do |session|
          error = expect_raises(Amber::HTTP2::Client::ConnectionLostError, CLOSED_INSIDE_THE_HEAD) { send_get(session) }
          error.message.should eq CLOSED_INSIDE_THE_HEAD
          session.usable?.should be_false
        end
      end

      it "raises InvalidResponseError for a complete malformed line the server closes after" do
        with_session_over(UnbufferedIO.new("HTTP/1.1 200 OK\r\nNoColon\r\n")) do |session|
          error = expect_raises(Amber::HTTP2::Client::InvalidResponseError, MALFORMED_SECTION) { send_get(session) }
          error.message.should eq MALFORMED_SECTION
        end
      end
    end

    context "just past the boundary: the server closes the connection before the head" do
      it "raises ConnectionLostError with the message of an unanswered request" do
        expect_refusal("", Amber::HTTP2::Client::ConnectionLostError, CLOSED_BEFORE_AN_ANSWER)
      end

      it "keeps that message for a client whose server closes without an answer" do
        with_client_of("", closes_after_it: true) do |client, server|
          expect_raises(Amber::HTTP2::Client::ConnectionLostError, CLOSED_BEFORE_AN_ANSWER) { client.get("/") }
          client.get("/next").body.should eq "ok"
          server.accepted_count.get.should eq 2
        end
      end
    end
  end

  describe "a reused connection whose next response head cannot be used" do
    {
      "malformed" => {"HTTP/1.1 200 OK\r\nNoColon\r\n", Amber::HTTP2::Client::InvalidResponseError, MALFORMED_SECTION},
      "cut off"   => {"HTTP/1.1 200 OK\r\nContent-Le", Amber::HTTP2::Client::ConnectionLostError, CLOSED_INSIDE_THE_HEAD},
    }.each do |description, (raw, error_class, message)|
      it "raises for a #{description} head, though the request may be sent again" do
        with_session_over([("HTTP/1.1 200 OK\r\n#{LENGTH_FIELD}\r\nok").to_slice, raw.to_slice]) do |session|
          send_get(session).body_io.gets_to_end.should eq "ok"
          error = expect_raises(Amber::HTTP2::Client::Error, message) { send_get(session) }
          error.class.should eq error_class
          error.message.should eq message
          session.usable?.should be_false
        end
      end
    end
  end

  describe "an interim response's header section" do
    it "raises InvalidResponseError for a line without a colon, though a final response follows" do
      expect_refusal("HTTP/1.1 103 Early Hints\r\nNoColon\r\nHTTP/1.1 200 OK\r\n#{LENGTH_FIELD}\r\nok",
        Amber::HTTP2::Client::InvalidResponseError, "The HTTP/1.1 interim response's header section is malformed")
    end

    it "raises ConnectionLostError when the server closes inside it" do
      expect_refusal("HTTP/1.1 103 Early Hints\r\nLink: </a.css>",
        Amber::HTTP2::Client::ConnectionLostError, "The server closed the HTTP/1.1 connection before its interim response's header section ended")
    end
  end
end

describe Amber::HTTP2::Client::ClockedIO do
  describe "#has_reached_the_end?" do
    it "is false before any read, and after a read that returned bytes" do
      io = Amber::HTTP2::Client::ClockedIO.new(UnbufferedIO.new("ok"), Amber::HTTP2::Client::RequestClock.new(1.second, nil))
      io.has_reached_the_end?.should be_false
      io.read(Bytes.new(2)).should eq 2
      io.has_reached_the_end?.should be_false
      io.has_received_response_bytes?.should be_true
    end

    it "is true after #read found the end of the input" do
      io = Amber::HTTP2::Client::ClockedIO.new(UnbufferedIO.new("ok"), Amber::HTTP2::Client::RequestClock.new(1.second, nil))
      io.read(Bytes.new(2)).should eq 2
      io.read(Bytes.new(1)).should eq 0
      io.has_reached_the_end?.should be_true
    end

    it "is false after a #read into an empty slice, which reads nothing" do
      io = Amber::HTTP2::Client::ClockedIO.new(UnbufferedIO.new(""), Amber::HTTP2::Client::RequestClock.new(1.second, nil))
      io.read(Bytes.empty).should eq 0
      io.has_reached_the_end?.should be_false
      io.has_received_response_bytes?.should be_false
    end

    it "is true after #peek found the end of the input, and false after a peek that held bytes" do
      io = Amber::HTTP2::Client::ClockedIO.new(PiecewiseIO.new(["ok".to_slice]), Amber::HTTP2::Client::RequestClock.new(1.second, nil))
      io.peek.should eq "ok".to_slice
      io.has_reached_the_end?.should be_false
      io.skip(2)
      io.peek.should eq Bytes.empty
      io.has_reached_the_end?.should be_true
    end
  end
end
