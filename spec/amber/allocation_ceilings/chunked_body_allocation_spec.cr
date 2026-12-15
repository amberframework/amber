require "../../spec_helper"

# Bytes allocated per read of a chunked request body, against a ceiling.
#
# RFC 9112 section 7.1 sets no size limit on a chunk-size line (its chunk
# extensions included) or on the trailer section. `HTTP::ChunkedContent`
# bounds both by its `max_headers_size`, which the server leaves at
# `HTTP::MAX_HEADERS_SIZE` (16,384): a chunk-size line of up to 16,384 bytes,
# CRLF included, and up to 16,384 bytes of trailer field lines, each CRLF
# excluded. The reader is Crystal 1.22.3's, or Amber's copy of it in
# `src/amber/server/chunked_content_trailer.cr` before that version. Each
# ceiling is the highest value measured over 50 runs of each reader on
# 2026-12-14 (crystal-alpha 1.22.3 for Crystal's, Crystal 1.20.0 for Amber's
# copy), plus 25 to 40 percent, rounded up
# (docs/decisions/0004-allocation-ceilings-are-measured-plus-a-quarter.md).
# The two readers allocate alike except for an accepted trailer: Amber's copy hands
# `HTTP.parse_header` a copy of the line without its CRLF, one more string of
# the line's size, so that case has a ceiling for each reader. An input one
# byte past a limit has its own ceiling, set the same way. A refused trailer
# stays below the accepted one, since the reader stops before keeping the
# field. A refused chunk-size line costs about 1.5 KB more than the accepted
# one: the line is read either way, and the refusal adds its exception and
# backtrace (the cut-off body shows that cost alone).

# Measured ranges: crystal-alpha 1.22.3 first, Crystal 1.20.0 second.
private CHUNKED_BODY_CEILING            =    896_u64 # 556 to 649; 597 to 656
private CHUNK_LINE_LIMIT_CEILING        = 22_528_u64 # 16,751 to 16,841; 16,823 to 16,950
private CHUNK_LINE_REFUSED_CEILING      = 24_576_u64 # 18,172 to 18,402; 18,081 to 18,244
private CHUNKED_TRAILER_REFUSED_CEILING = 24_576_u64 # 17,958 to 18,251; 18,141 to 18,372
private CHUNKED_CUT_OFF_CEILING         =  2_688_u64 # 1,534 to 2,080; 1,680 to 1,915

{% if compare_versions(Crystal::VERSION, "1.22.3") < 0 %}
  # Amber's copy of the reader: measured 49,805 to 49,937 over 50 runs on
  # Crystal 1.20.0, and 49,777 to 50,011 counting the control runs.
  private CHUNKED_TRAILER_LIMIT_CEILING = 63_488_u64
{% else %}
  # Crystal's reader: measured 33,321 to 33,555 on crystal-alpha 1.22.3.
  private CHUNKED_TRAILER_LIMIT_CEILING = 43_008_u64
{% end %}

private CHUNK_LINE_REFUSAL = "Invalid HTTP chunked content: invalid chunk line"
private TRAILER_REFUSAL    = "Invalid HTTP chunked content: invalid trailer"
private CUT_OFF_REFUSAL    = "Invalid HTTP chunked content"

# The opening of a trailer field line, up to where its padded value starts.
private TRAILER_OPENING = "X-Padding: "

# A body of one chunk, `hello`, whose chunk-size line takes
# *line_bytesize* bytes, CRLF included, padded with one chunk extension.
private def body_with_chunk_line_of(line_bytesize : Int32) : String
  extension = "a" * (line_bytesize - "5;\r\n".bytesize)
  "5;#{extension}\r\nhello\r\n0\r\n\r\n"
end

# A body of one chunk, `hello`, ending in one trailer field line of
# *field_bytesize* bytes, CRLF excluded.
private def body_with_trailer_of(field_bytesize : Int32) : String
  value = "v" * (field_bytesize - TRAILER_OPENING.bytesize)
  "5\r\nhello\r\n0\r\n#{TRAILER_OPENING}#{value}\r\n\r\n"
end

# Reads *body* to its end as the server's request body reader does.
private def read_chunked(body : String) : {String, HTTP::Headers}
  content = HTTP::ChunkedContent.new(IO::Memory.new(body))
  {content.gets_to_end, content.headers}
end

# Reads *body*, expecting *error_class* with exactly *message*.
private def expect_chunked_refusal(body : String, error_class : Exception.class, message : String) : Nil
  error = expect_raises(Exception, message) { read_chunked(body) }
  error.class.should eq error_class
  error.message.should eq message
end

private def chunked_limit : Int32
  HTTP::MAX_HEADERS_SIZE
end

describe "Chunked body allocation ceilings" do
  it "reads an ordinary one-chunk body within its ceiling" do
    body = "5\r\nhello\r\n0\r\n\r\n"
    read_chunked(body)[0].should eq "hello"

    expect_allocation_under(CHUNKED_BODY_CEILING, "chunked body, one 5-byte chunk") do
      read_chunked(body)
    end
  end

  describe "chunk-size line" do
    context "at the boundary: a chunk-size line of max_headers_size bytes, CRLF included" do
      it "is read within its ceiling" do
        body = body_with_chunk_line_of(chunked_limit)
        body.index!("\r\n").should eq chunked_limit - 2
        read_chunked(body)[0].should eq "hello"

        expect_allocation_under(CHUNK_LINE_LIMIT_CEILING, "chunked body, #{chunked_limit}-byte chunk-size line") do
          read_chunked(body)
        end
      end
    end

    context "just past the boundary: one byte longer" do
      it "is refused within its ceiling" do
        body = body_with_chunk_line_of(chunked_limit + 1)
        expect_chunked_refusal(body, IO::Error, CHUNK_LINE_REFUSAL)

        expect_allocation_under(CHUNK_LINE_REFUSED_CEILING, "chunked body, #{chunked_limit + 1}-byte chunk-size line refused") do
          expect_raises(IO::Error, CHUNK_LINE_REFUSAL) { read_chunked(body) }
        end
      end
    end
  end

  describe "trailer section" do
    context "at the boundary: a trailer field line of max_headers_size bytes, CRLF excluded" do
      it "is read within its ceiling" do
        body = body_with_trailer_of(chunked_limit)
        text, trailer = read_chunked(body)
        text.should eq "hello"
        trailer["X-Padding"].bytesize.should eq chunked_limit - TRAILER_OPENING.bytesize

        expect_allocation_under(CHUNKED_TRAILER_LIMIT_CEILING, "chunked body, #{chunked_limit}-byte trailer") do
          read_chunked(body)
        end
      end
    end

    context "just past the boundary: one byte longer" do
      it "is refused within its ceiling" do
        body = body_with_trailer_of(chunked_limit + 1)
        expect_chunked_refusal(body, IO::Error, TRAILER_REFUSAL)

        expect_allocation_under(CHUNKED_TRAILER_REFUSED_CEILING, "chunked body, #{chunked_limit + 1}-byte trailer refused") do
          expect_raises(IO::Error, TRAILER_REFUSAL) { read_chunked(body) }
        end
      end
    end
  end

  context "missing: the body ends inside chunk data" do
    it "is refused within its ceiling" do
      body = "5\r\nhel"
      expect_chunked_refusal(body, IO::EOFError, CUT_OFF_REFUSAL)

      expect_allocation_under(CHUNKED_CUT_OFF_CEILING, "chunked body cut inside chunk data") do
        expect_raises(IO::EOFError, CUT_OFF_REFUSAL) { read_chunked(body) }
      end
    end
  end
end
