require "spec"
require "../../../src/amber/markdown"

describe Amber::Markdown::HTMLEntities::Decoder do
  describe ".decode" do
    it "decodes code points above U+10FFF" do
      Amber::Markdown::HTMLEntities::Decoder.decode("&#x1F600;").should eq("\u{1F600}")
      Amber::Markdown::HTMLEntities::Decoder.decode("&#128512;").should eq("\u{1F600}")
      Amber::Markdown::HTMLEntities::Decoder.decode("&#x10FFFF;").should eq("\u{10FFFF}")
    end

    it "replaces code points that are not characters" do
      Amber::Markdown::HTMLEntities::Decoder.decode("&#x110000;").should eq("�")
      Amber::Markdown::HTMLEntities::Decoder.decode("&#9999999;").should eq("�")
      Amber::Markdown::HTMLEntities::Decoder.decode("&#xD800;").should eq("�")
      Amber::Markdown::HTMLEntities::Decoder.decode("&#0;").should eq("�")
    end

    it "leaves a numeric reference with no semicolon as written" do
      Amber::Markdown::HTMLEntities::Decoder.decode("&#5").should eq("&#5")
      Amber::Markdown::HTMLEntities::Decoder.decode("&#x41 and &#65").should eq("&#x41 and &#65")
    end

    it "leaves a numeric reference with too many digits as written" do
      Amber::Markdown::HTMLEntities::Decoder.decode("&#9999999999;").should eq("&#9999999999;")
      Amber::Markdown::HTMLEntities::Decoder.decode("&#x1234567;").should eq("&#x1234567;")
    end

    it "decodes named and numeric references that are well formed" do
      Amber::Markdown::HTMLEntities::Decoder.decode("&amp; &#65; &#x42;").should eq("& A B")
    end
  end

  describe ".decode_entity" do
    it "returns the text as written when the digits do not fit a number" do
      Amber::Markdown::HTMLEntities::Decoder.decode_entity("#99999999999999999999").should eq("&#99999999999999999999;")
      Amber::Markdown::HTMLEntities::Decoder.decode_entity("#xFFFFFFFFFFFFFFFFFFFF").should eq("&#xFFFFFFFFFFFFFFFFFFFF;")
      Amber::Markdown::HTMLEntities::Decoder.decode_entity("#x").should eq("&#x;")
      Amber::Markdown::HTMLEntities::Decoder.decode_entity("#").should eq("&#;")
    end
  end
end

describe "Amber::Markdown character references" do
  it "renders a code point above U+10FFF" do
    Amber::Markdown.to_html("&#x1F600;").should eq("<p>\u{1F600}</p>\n")
  end

  it "keeps a title's numeric reference with no semicolon as written" do
    html = Amber::Markdown.to_html(%([x](https://example.com "&#5")))

    html.should eq(%(<p><a href="https://example.com" title="&amp;#5">x</a></p>\n))
  end

  it "renders a destination holding an oversized numeric reference" do
    safe_options = Amber::Markdown::Options.new(safe: true)

    Amber::Markdown.to_html("[x](&#9999999999;)", safe_options).should eq(%(<p><a href="&amp;#9999999999;">x</a></p>\n))
    Amber::Markdown.to_html("[x](&#x99999999999;)").should eq(%(<p><a href="&amp;#x99999999999;">x</a></p>\n))
  end
end
