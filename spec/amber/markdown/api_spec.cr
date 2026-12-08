require "spec"
require "../../../src/amber/markdown"

describe Amber::Markdown do
  describe ".to_html" do
    it "renders GFM extensions by default" do
      Amber::Markdown.to_html("~~strike~~").should eq("<p><del>strike</del></p>\n")
    end

    context "at the boundary: gfm set to false" do
      it "disables strikethrough, tables, task lists, and bare URL autolinks while keeping footnotes" do
        options = Amber::Markdown::Options.new(gfm: false)

        Amber::Markdown.to_html("~~strike~~", options).should eq("<p>~~strike~~</p>\n")
        Amber::Markdown.to_html("| A | B |\n|---|---|\n| 1 | 2 |", options).should_not contain("<table>")
        Amber::Markdown.to_html("- [x] done\n- [ ] todo", options).should_not contain("<input")
        Amber::Markdown.to_html("Visit https://example.com and www.example.com", options).should_not contain("<a ")

        footnote_html = Amber::Markdown.to_html("Text[^1].\n\n[^1]: Note.", options)
        footnote_html.should contain(%(<li id="fn-1">\n<p>Note. <a href="#fnref-1">&#8617;</a></p>\n</li>))
      end
    end

    context "just past the boundary: tab-indented blockquote advance_next_nonspace column tracking" do
      it "does not leave spurious leading spaces inside a code block nested in an indented blockquote" do
        html = Amber::Markdown.to_html("  >\t\tfoo")
        html.should eq("<blockquote>\n<pre><code>foo\n</code></pre>\n</blockquote>\n")
        html.includes?("<code>  foo").should be_false
      end
    end
  end
end

describe Amber::Markdown::Options do
  describe "#base_url" do
    it "it disabled by default" do
      options = Amber::Markdown::Options.new
      Amber::Markdown.to_html("[foo](bar)", options).should eq %(<p><a href="bar">foo</a></p>\n)
      Amber::Markdown.to_html("![](bar)", options).should eq %(<p><img src="bar" alt="" /></p>\n)
    end

    it "absolutizes relative urls" do
      options = Amber::Markdown::Options.new
      options.base_url = URI.parse("http://example.com")
      Amber::Markdown.to_html("[foo](bar)", options).should eq %(<p><a href="http://example.com/bar">foo</a></p>\n)
      Amber::Markdown.to_html("[foo](https://example.com/baz)", options).should eq %(<p><a href="https://example.com/baz">foo</a></p>\n)
      Amber::Markdown.to_html("![](bar)", options).should eq %(<p><img src="http://example.com/bar" alt="" /></p>\n)
      Amber::Markdown.to_html("![](https://example.com/baz)", options).should eq %(<p><img src="https://example.com/baz" alt="" /></p>\n)
    end
  end

  describe "#gfm" do
    it "defaults to true" do
      Amber::Markdown::Options.new.gfm.should be_true
    end

    context "at the boundary: explicit true and false values" do
      it "stores the requested boolean setting" do
        Amber::Markdown::Options.new(gfm: true).gfm.should be_true
        Amber::Markdown::Options.new(gfm: false).gfm.should be_false
      end
    end

    context "just past the boundary: toggling gfm to false disables GFM extensions" do
      it "prevents strikethrough rendering when set to false" do
        options = Amber::Markdown::Options.new
        options.gfm = false
        Amber::Markdown.to_html("~~disabled~~", options).includes?("<del>").should be_false
      end
    end
  end
end

describe Amber::Markdown::Parser::Inline do
  describe "#parse" do
    it "parses strikethrough and bare URL autolinks when gfm is true" do
      options = Amber::Markdown::Options.new(gfm: true)
      document = Amber::Markdown::Parser::Block.parse("~~del~~ https://example.com", options)
      html = Amber::Markdown::HTMLRenderer.new(options).render(document)

      html.should eq(%(<p><del>del</del> <a href="https://example.com">https://example.com</a></p>\n))
    end

    context "at the boundary: gfm set to false on inline parsing" do
      it "leaves double tildes and bare URLs as plain text nodes" do
        options = Amber::Markdown::Options.new(gfm: false)
        document = Amber::Markdown::Parser::Block.parse("~~del~~ https://example.com www.example.com", options)
        html = Amber::Markdown::HTMLRenderer.new(options).render(document)

        html.should eq("<p>~~del~~ https://example.com www.example.com</p>\n")
      end
    end

    context "just past the boundary: gfm disabled emits no del or autolink markup" do
      it "produces neither del tags nor anchor tags for GFM inline syntax" do
        options = Amber::Markdown::Options.new(gfm: false)
        document = Amber::Markdown::Parser::Block.parse("~~strike~~ and https://example.com", options)
        html = Amber::Markdown::HTMLRenderer.new(options).render(document)

        html.includes?("<del>").should be_false
        html.includes?("<a ").should be_false
      end
    end
  end
end
