require "spec"
require "../../../src/amber/markdown"

describe "Footnotes" do
  it "renders a footnote reference as a superscript link" do
    result = Amber::Markdown.to_html("Text with a footnote[^1].\n\n[^1]: This is the footnote.")
    result.should contain(%(<sup class="footnote-ref"><a href="#fn-1" id="fnref-1">1</a></sup>))
  end

  it "renders footnote definitions in a section at the end" do
    result = Amber::Markdown.to_html("Text[^1].\n\n[^1]: Footnote content.")
    result.should contain(%(<section class="footnotes">))
    result.should contain(%(<ol>))
    result.should contain(%(<li id="fn-1">))
    result.should contain("Footnote content.")
    result.should contain(%(<a href="#fnref-1">&#8617;</a>))
    result.should contain(%(</ol>))
    result.should contain(%(</section>))
  end

  it "numbers footnotes in order of first reference" do
    result = Amber::Markdown.to_html("First[^a] and second[^b].\n\n[^a]: Note A.\n\n[^b]: Note B.")
    result.should contain(%(<a href="#fn-a" id="fnref-a">1</a>))
    result.should contain(%(<a href="#fn-b" id="fnref-b">2</a>))
  end

  it "renders multiple footnote references" do
    markdown = "Paragraph one[^1].\n\nParagraph two[^2].\n\n[^1]: First note.\n\n[^2]: Second note."
    result = Amber::Markdown.to_html(markdown)
    result.should contain(%(<li id="fn-1">))
    result.should contain(%(<li id="fn-2">))
    result.should contain("First note.")
    result.should contain("Second note.")
  end

  it "collects multiple separate footnote definition paragraphs inside their list items without leaving them in the body" do
    markdown = "First[^1], second[^2], and third[^3].\n\n[^1]: First note.\n\n[^2]: Second note.\n\n[^3]: Third note."
    result = Amber::Markdown.to_html(markdown)
    result.should contain(%(<li id="fn-1">\n<p>First note. <a href="#fnref-1">&#8617;</a></p>\n</li>))
    result.should contain(%(<li id="fn-2">\n<p>Second note. <a href="#fnref-2">&#8617;</a></p>\n</li>))
    result.should contain(%(<li id="fn-3">\n<p>Third note. <a href="#fnref-3">&#8617;</a></p>\n</li>))
    result.should_not contain(": Second note.</p>")
    result.should_not contain(": Third note.</p>")
  end

  it "handles footnotes with text labels" do
    result = Amber::Markdown.to_html("Text[^note].\n\n[^note]: A named footnote.")
    result.should contain(%(<sup class="footnote-ref"><a href="#fn-note" id="fnref-note">1</a></sup>))
    result.should contain(%(<li id="fn-note">))
    result.should contain("A named footnote.")
  end

  it "does not render footnotes section when there are no references" do
    result = Amber::Markdown.to_html("Just plain text.")
    result.should_not contain(%(<section class="footnotes">))
  end

  it "renders footnote reference inline in text" do
    result = Amber::Markdown.to_html("Hello[^1] world.\n\n[^1]: Greetings.")
    result.should contain("Hello")
    result.should contain(%(<sup class="footnote-ref">))
    result.should contain("world.")
  end

  it "handles footnote reference without definition gracefully" do
    result = Amber::Markdown.to_html("Text[^missing].")
    result.should contain(%(<sup class="footnote-ref"><a href="#fn-missing" id="fnref-missing">1</a></sup>))
    # Should still render the section but with empty content
    result.should contain(%(<section class="footnotes">))
  end
end

describe Amber::Markdown::Parser::Block do
  describe "#parse" do
    it "collects multiple separate footnote definition paragraphs without aborting AST traversal" do
      document = Amber::Markdown::Parser::Block.parse("One[^1] two[^2].\n\n[^1]: Alpha\n\n[^2]: Beta")
      html = Amber::Markdown::HTMLRenderer.new(Amber::Markdown::Options.new).render(document)

      html.should contain(%(<li id="fn-1">\n<p>Alpha <a href="#fnref-1">&#8617;</a></p>\n</li>))
      html.should contain(%(<li id="fn-2">\n<p>Beta <a href="#fnref-2">&#8617;</a></p>\n</li>))
    end

    context "at the boundary: single-word footnote definitions and gfm disabled" do
      it "preserves single-word footnote definitions and skips task list markers when gfm is false" do
        options = Amber::Markdown::Options.new(gfm: false)
        document = Amber::Markdown::Parser::Block.parse("- [x] item[^1]\n\n[^1]: Solo.", options)
        html = Amber::Markdown::HTMLRenderer.new(options).render(document)

        html.should contain(%(<li id="fn-1">\n<p>Solo. <a href="#fnref-1">&#8617;</a></p>\n</li>))
        html.should_not contain("<input")
      end
    end

    context "just past the boundary: tab-indented blockquote and removed footnote paragraphs" do
      it "removes all footnote paragraphs from body output and tracks tab column offset accurately" do
        document = Amber::Markdown::Parser::Block.parse("  >\t\tfoo\n\nRef[^1][^2].\n\n[^1]: One\n\n[^2]: Two")
        html = Amber::Markdown::HTMLRenderer.new(Amber::Markdown::Options.new).render(document)

        html.should contain("<blockquote>\n<pre><code>foo\n</code></pre>\n</blockquote>\n")
        html.includes?("<code>  foo").should be_false
        html.includes?(": Two</p>").should be_false
      end
    end
  end
end

describe Amber::Markdown::Rule::Paragraph do
  describe "#token" do
    it "does not consume single-word footnote definitions as link reference definitions" do
      html = Amber::Markdown.to_html("Ref[^1].\n\n[^1]: Note.")
      html.should contain(%(<li id="fn-1">\n<p>Note. <a href="#fnref-1">&#8617;</a></p>\n</li>))
    end

    context "at the boundary: ordinary link reference definition alongside footnote definition" do
      it "still resolves standard link references while keeping footnote definitions" do
        html = Amber::Markdown.to_html("[link][ref][^1]\n\n[ref]: https://example.com\n\n[^1]: Note.")
        html.should contain(%(<a href="https://example.com">link</a>))
        html.should contain(%(<li id="fn-1">\n<p>Note. <a href="#fnref-1">&#8617;</a></p>\n</li>))
      end
    end

    context "at the boundary: link definitions on the lines after a footnote definition" do
      it "resolves the links after one-word and longer footnotes, and keeps the footnotes" do
        ["Note.", "A longer note with several words."].each do |note|
          html = Amber::Markdown.to_html("See [the guide][guide] and [the API][api].[^1][^2]\n\n[^1]: #{note}\n[guide]: /guide\n[^2]: Second.\n[api]: /api")
          html.should contain(%(<a href="/guide">the guide</a>))
          html.should contain(%(<a href="/api">the API</a>))
          html.should contain(%(<li id="fn-1">\n<p>#{note} <a href="#fnref-1">&#8617;</a></p>\n</li>))
          html.should contain(%(<li id="fn-2">\n<p>Second. <a href="#fnref-2">&#8617;</a></p>\n</li>))
          html.should_not contain("[guide]:")
          html.should_not contain("[api]:")
        end
      end
    end

    context "just past the boundary: unreferenced single-word footnote definition" do
      it "removes the footnote paragraph without populating refmap or emitting a footnotes section" do
        options = Amber::Markdown::Options.new
        parser = Amber::Markdown::Parser::Block.new(options)
        document = parser.parse("Plain.\n\n[^1]: Note.")
        html = Amber::Markdown::HTMLRenderer.new(options).render(document)

        parser.refmap.should be_empty
        html.should eq("<p>Plain.</p>\n")
        html.includes?("Note.").should be_false
        html.includes?("footnotes").should be_false
      end
    end
  end
end
