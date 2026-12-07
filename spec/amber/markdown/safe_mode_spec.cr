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
