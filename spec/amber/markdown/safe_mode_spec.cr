require "spec"
require "../../../src/amber/markdown"

private def render_safely(source : String) : String
  Amber::Markdown.to_html(source, Amber::Markdown::Options.new(safe: true))
end

# The attributes a browser's HTML tokenizer builds for the first `<name ...>`
# start tag in the rendered HTML (WHATWG HTML, section 13.2.5, the attribute
# name and attribute value states). Reading the tag this way shows injected
# attributes, which a comparison of text alone would miss.
private def first_element(html : String, name : String) : Hash(String, String)
  start = html.index("<#{name}") || raise "no <#{name}> element in #{html.inspect}"
  reader = Char::Reader.new(html, start + name.bytesize + 1)
  attributes = {} of String => String

  loop do
    while reader.current_char.ascii_whitespace? || reader.current_char == '/'
      reader.next_char
    end
    break if reader.current_char == '>' || !reader.has_next?

    attribute_name = String.build do |io|
      until reader.current_char.ascii_whitespace? || reader.current_char.in?('=', '>', '/') || !reader.has_next?
        io << reader.current_char.downcase
        reader.next_char
      end
    end
    while reader.current_char.ascii_whitespace?
      reader.next_char
    end

    value = ""
    if reader.current_char == '='
      reader.next_char
      while reader.current_char.ascii_whitespace?
        reader.next_char
      end
      quote = reader.current_char
      if quote.in?('"', '\'')
        reader.next_char
        value = String.build do |io|
          until reader.current_char == quote || !reader.has_next?
            io << reader.current_char
            reader.next_char
          end
        end
        reader.next_char
      else
        value = String.build do |io|
          until reader.current_char.ascii_whitespace? || reader.current_char == '>' || !reader.has_next?
            io << reader.current_char
            reader.next_char
          end
        end
      end
    end

    attributes[attribute_name] = decode_character_references(value) unless attributes.has_key?(attribute_name)
  end

  attributes
end

private def decode_character_references(value : String) : String
  value.gsub("&quot;", "\"").gsub("&lt;", "<").gsub("&gt;", ">").gsub("&amp;", "&")
end

private def attribute_names(element : Hash(String, String)) : Array(String)
  element.keys.sort!
end

describe "Amber::Markdown safe mode" do
  describe "an image whose destination is dropped" do
    it "keeps the alt text inside the alt attribute" do
      html = render_safely("![ onerror=alert(1) data-x=](javascript:alert(1))")

      html.should eq(%(<p><img src="" alt=" onerror=alert(1) data-x=" /></p>\n))
      image = first_element(html, "img")
      attribute_names(image).should eq(["alt", "src"])
      image["alt"].should eq(" onerror=alert(1) data-x=")
      image["src"].should eq("")
    end

    it "keeps a title inside the title attribute" do
      html = render_safely(%(![x](javascript:alert(1) "t onload=alert(2)")))

      image = first_element(html, "img")
      attribute_names(image).should eq(["alt", "src", "title"])
      image["title"].should eq("t onload=alert(2)")
    end

    it "keeps quotes in alt text and titles inside their attributes" do
      html = render_safely(%(![a" onerror="alert(1)](vbscript:x 'b" onload="alert(2)')))

      image = first_element(html, "img")
      attribute_names(image).should eq(["alt", "src", "title"])
    end
  end

  describe "markup inside an image's alt text" do
    it "writes a footnote reference as its number inside the alt attribute" do
      html = render_safely("![a[^1]](x.png)\n\n[^1]: note")

      image = first_element(html, "img")
      attribute_names(image).should eq(["alt", "src"])
      image["alt"].should eq("a[1]")
      image["src"].should eq("x.png")
    end

    it "leaves raw HTML out of the alt attribute in safe mode" do
      html = render_safely(%(![a<b class="x" onclick="alert(1)">c](x.png)))

      image = first_element(html, "img")
      attribute_names(image).should eq(["alt", "src"])
      image["alt"].should eq("ac")
    end

    it "writes raw HTML as text inside the alt attribute when safe mode is off" do
      html = Amber::Markdown.to_html(%(![a<b class="x">c](x.png)))

      image = first_element(html, "img")
      attribute_names(image).should eq(["alt", "src"])
      image["alt"].should eq(%(a<b class="x">c))
    end
  end

  describe "destinations that are dropped" do
    {
      "javascript:alert(1)",
      "JaVaScRiPt:alert(1)",
      "vbscript:msgbox(1)",
      "file:///etc/passwd",
      "data:text/html;base64,PHNjcmlwdD5hbGVydCgxKTwvc2NyaXB0Pg==",
      "data:image/svg+xml,%3Csvg%20onload=alert(1)%3E",
      "&#106;avascript:alert(1)",
      "&#x6A;avascript:alert(1)",
      "&#74;avascript&colon;alert(1)",
      "intent://evil#Intent;end",
      "javascript%3Aalert(1)",
      "DATA:image/svg+xml,%3Csvg%20onload=alert(1)%3E",
      "Data:Text/HTML,x",
      "livescript:alert(1)",
    }.each do |destination|
      it "drops a link to #{destination}" do
        html = render_safely("[x](#{destination})")

        attribute_names(first_element(html, "a")).should be_empty
      end

      it "drops an image from #{destination}" do
        html = render_safely("![x](#{destination})")

        first_element(html, "img")["src"].should eq("")
      end
    end

    it "drops a destination given through a link reference definition" do
      html = render_safely("[x][r]\n\n[r]: javascript:alert(1)")

      attribute_names(first_element(html, "a")).should be_empty
    end

    it "drops an image destination given through a link reference definition" do
      html = render_safely("![r]\n\n[r]: vbscript:msgbox(1)")

      first_element(html, "img")["src"].should eq("")
    end

    it "drops an autolink with a dropped scheme" do
      html = render_safely("<javascript:alert(1)>")

      attribute_names(first_element(html, "a")).should be_empty
    end
  end

  describe "destinations that are kept" do
    {
      "https://example.com/profile:42"       => "https://example.com/profile:42",
      "https://example.com/data:1/file:2"    => "https://example.com/data:1/file:2",
      "http://example.com/?next=javascript:" => "http://example.com/?next=javascript:",
      "/files/file:name"                     => "/files/file:name",
      "relative/path"                        => "relative/path",
      "#fragment"                            => "#fragment",
      "?query=vbscript:1"                    => "?query=vbscript:1",
      "mailto:someone@example.com"           => "mailto:someone@example.com",
      "tel:+15555550100"                     => "tel:+15555550100",
      "ftp://example.com/file"               => "ftp://example.com/file",
      "HTTPS://EXAMPLE.COM/"                 => "HTTPS://EXAMPLE.COM/",
    }.each do |destination, expected|
      it "keeps a link to #{destination}" do
        html = render_safely("[x](#{destination})")

        first_element(html, "a")["href"].should eq(expected)
      end
    end

    it "keeps an image from a data URL holding a listed image type" do
      html = render_safely("![x](data:image/png;base64,iVBORw0KGgo=)")

      first_element(html, "img")["src"].should eq("data:image/png;base64,iVBORw0KGgo=")
    end

    # A control character or space written as an entity is percent-encoded
    # in the destination, so a browser reads a relative reference, not a
    # scheme.
    {
      "&#1;javascript:alert(1)"  => "%01javascript:alert(1)",
      "&#32;javascript:alert(1)" => "%20javascript:alert(1)",
    }.each do |destination, expected|
      it "keeps #{destination} as the relative reference #{expected}" do
        html = render_safely("[x](#{destination})")

        first_element(html, "a")["href"].should eq(expected)
      end
    end

    it "keeps a doubly encoded entity as the relative text it is" do
      html = render_safely("[x](&amp;#106;avascript:alert(1))")

      first_element(html, "a")["href"].should eq("&#106;avascript:alert(1)")
    end

    it "keeps a destination holding an eight-digit numeric reference as written" do
      html = render_safely("[x](&#10000000;javascript:alert(1))")

      first_element(html, "a")["href"].should eq("&#10000000;javascript:alert(1)")
    end

    it "keeps a link to a data URL holding a listed image type" do
      html = render_safely("[x](data:image/png;base64,iVBORw0KGgo=)")

      first_element(html, "a")["href"].should eq("data:image/png;base64,iVBORw0KGgo=")
    end

    it "keeps a destination whose encoded tab stops it from being a scheme" do
      html = render_safely("[x](java&#9;script:alert(1))")

      first_element(html, "a")["href"].should eq("java%09script:alert(1)")
    end
  end

  it "keeps every destination when safe mode is off" do
    html = Amber::Markdown.to_html("[x](javascript:alert(1))")

    html.should eq(%(<p><a href="javascript:alert(1)">x</a></p>\n))
  end
end
