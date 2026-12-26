require "../../../spec_helper"

private def cookies_from(header : String) : Hash(String, String)
  cookies = {} of String => String
  Amber::Router::Cookies::HeaderParser.each_cookie(header) { |cookie| cookies[cookie.name] = cookie.value }
  cookies
end

describe Amber::Router::Cookies::HeaderParser do
  it "reads pairs, trims whitespace and unwraps quotes" do
    cookies_from(%(a=1; b = 2; c="three")).should eq({"a" => "1", "b" => "2", "c" => "three"})
  end

  it "keeps an equals sign inside a value" do
    cookies_from("flavor=abc==").should eq({"flavor" => "abc=="})
  end

  it "leaves out a malformed pair and keeps its neighbors" do
    cookies_from(%(good=1; noequals; bad"name=2; also=3)).should eq({"good" => "1", "also" => "3"})
  end

  it "keeps the first of two cookies joined by a bare semicolon, as request.cookies does" do
    cookies_from("session=A;session=B").should eq({"session" => "A"})
  end

  it "does not raise on a name the cookie type rejects" do
    cookies_from(%(é=1; b=2)).should eq({"b" => "2"})
  end

  it "takes exactly the single-byte names the cookie type takes" do
    (0..255).each do |byte|
      name = String.new(Bytes[byte.to_u8])
      is_taken = begin
        HTTP::Cookie.new(name, "1")
        true
      rescue IO::Error
        false
      end
      # "a" on both sides keeps whitespace inside the name.
      cookies_from("a#{name}a=1").has_key?("a#{name}a").should eq(is_taken)
    end
  end

  it "skips a pair with an invalid name for no more memory than a valid pair takes" do
    valid, invalid = {"ab=1; ", "a(=1; "}.map do |pair|
      header = pair * 2_000
      bytes = 0_u64
      2.times do
        GC.collect
        before = GC.stats.total_bytes
        Amber::Router::Cookies::HeaderParser.each_cookie(header) { }
        bytes = GC.stats.total_bytes - before
      end
      bytes
    end
    # A raised and rescued error takes several times the memory of a cookie.
    invalid.should be <= valid
  end

  it "answers no cookies for an empty header" do
    cookies_from("").should be_empty
  end

  it "agrees with the standard library on generated hostile headers" do
    list_of_pieces = ["a", "b", "session", "=", "=", ";", "; ", "; ", " ", "\t", "\"", "\\", ",", "1", "x y", "(", "é", "%3D", ""]
    random = Random.new(20261106)

    60_000.times do
      header = String.build { |text| random.rand(1..10).times { text << list_of_pieces.sample(random) } }

      expected = begin
        HTTP::Cookies.from_client_headers(HTTP::Headers{"Cookie" => header}).to_h.transform_values(&.value)
      rescue IO::Error | ArgumentError
        # The standard library raises on this header. Amber answers with the valid pairs.
        next
      end

      fail "#{header.inspect}: standard library says #{expected}, Amber says #{cookies_from(header)}" unless cookies_from(header) == expected
    end
  end

  it "agrees with the standard library on well-formed headers" do
    {"a=1", "a=1; b=2", %(a="1"; b=2), "session=abc%3D%3D; theme=dark"}.each do |header|
      standard_headers = HTTP::Headers{"Cookie" => header}
      expected = HTTP::Cookies.from_client_headers(standard_headers).to_h.transform_values(&.value)
      cookies_from(header).should eq(expected)
    end
  end
end

describe Amber::Router::Cookies::HeaderParser do
  # RFC 6265 section 4.1.1. The reader also accepts an embedded space.
  it "stops at the first invalid octet and keeps adjacent pairs" do
    {"!" => "x!y", "~" => "x~y", " " => "x y", "\x1f" => "x", "\x7f" => "x",
     "," => "x", "\\" => "x", "\"" => "x"}.each do |octet, expected|
      cookies_from("first=f; a=x#{octet}y; last=l").should eq({"first" => "f", "a" => expected, "last" => "l"})
    end
  end

  # RFC 6265 section 4.2.1. The field budget counts each field CRLF and excludes the empty terminator.
  it "reads all pairs at the header limit and answers 431 one byte over" do
    Amber::Router::Cookies::Store.from_headers(HTTP::Headers.new).should be_empty
    Amber::Router::Cookies::Store.from_headers(HTTP::Headers{"Cookie" => ""}).should be_empty
    Amber::Router::Cookies::Store.from_headers(HTTP::Headers{"Cookie" => "a=1"})["a"].value.should eq "1"
    pairs = String.build do |io|
      1900_u16.times { |i| io << "c" << i << "=1; " }
    end
    prefix = "Cookie: #{pairs}end="
    block = prefix + "x" * (16_384 - prefix.bytesize - 2) + "\r\n"
    block.bytesize.should eq 16_384
    request = HTTP::Request.from_io(IO::Memory.new("GET / HTTP/1.1\r\n#{block}\r\n"))
    if request.is_a?(HTTP::Request)
      cookies = Amber::Router::Cookies::Store.from_headers(request.headers)
      cookies.size.should eq 1901
      1900_u16.times { |i| cookies["c#{i}"].value.should eq "1" }
      cookies["end"].value.should eq "x" * (16_384 - prefix.bytesize - 2)
    else
      fail "expected a request at 16384 bytes, got #{request}"
    end
    over = "GET / HTTP/1.1\r\n#{prefix}x#{block.byte_slice(prefix.bytesize, block.bytesize - prefix.bytesize)}\r\n"
    HTTP::Request.from_io(IO::Memory.new(over)).should eq HTTP::Status::REQUEST_HEADER_FIELDS_TOO_LARGE
  end
end

# RFC 6265 section 4.1.1: a cookie-name is a token of at least one character.
describe "a Cookie pair's name" do
  {
    "no name"                 => "=1",
    "a name of only spaces"   => "  =1",
    "a separator in the name" => "x(y=1",
    "a separator as the name" => "@=1",
    "an empty name and value" => "=",
    "a space inside the name" => "x y=1",
  }.each do |description, malformed_pair|
    it "leaves out only the pair with #{description}" do
      cookies_from("a=1; #{malformed_pair}; b=2").should eq({"a" => "1", "b" => "2"})
    end
  end

  it "may be one byte long" do
    cookies_from("a=1; !=2; ~=3").should eq({"a" => "1", "!" => "2", "~" => "3"})
  end
end

# RFC 6265 section 4.1.1. The reader also accepts a space inside the value.
describe "a quoted Cookie value" do
  {
    "gives the text between the quotes, its space included" => {"\"x y\"", "x y"},
    "is empty when the closing quote is missing"            => {"\"x y", ""},
    "is empty when nothing is between the quotes"           => {"\"\"", ""},
    "is empty when only the opening quote is sent"          => {"\"", ""},
  }.each do |outcome, (sent_value, value)|
    it "#{outcome}, and the next pair is read" do
      cookies_from("first=f; quoted=#{sent_value}; last=l").should eq({"first" => "f", "quoted" => value, "last" => "l"})
    end
  end
end
