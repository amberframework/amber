require "spec"
require "../../../src/amber/markdown"

describe Amber::Markdown do
  describe ".to_html_with_toc" do
    it "returns html and toc as a named tuple with matching heading anchors" do
      result = Amber::Markdown.to_html_with_toc("# Hello")
      result[:html].should contain(%(<h1><a id="anchor-Hello" class="anchor" href="#anchor-Hello"></a>Hello</h1>))
      result[:toc].should contain(%(href="#anchor-Hello"))
    end

    it "generates a toc with heading entries" do
      markdown = "# Heading 1\n\nSome text.\n\n## Heading 2\n\nMore text.\n\n### Heading 3"
      result = Amber::Markdown.to_html_with_toc(markdown)

      result[:toc].should contain(%(<ul class="toc">))
      result[:toc].should contain(%(toc-level-1))
      result[:toc].should contain(%(toc-level-2))
      result[:toc].should contain(%(toc-level-3))
      result[:toc].should contain(%(Heading 1))
      result[:toc].should contain(%(Heading 2))
      result[:toc].should contain(%(Heading 3))
    end

    it "generates anchor links in toc entries" do
      result = Amber::Markdown.to_html_with_toc("# Hello\n\n## World")
      result[:toc].should contain(%(href="#anchor-))
      result[:toc].should contain(%(Hello))
      result[:toc].should contain(%(World))
    end

    it "returns empty toc when there are no headings" do
      result = Amber::Markdown.to_html_with_toc("Just a paragraph.")
      result[:html].should contain("<p>Just a paragraph.</p>")
      result[:toc].should eq("")
    end

    it "returns empty html and toc for empty source" do
      result = Amber::Markdown.to_html_with_toc("")
      result[:html].should eq("")
      result[:toc].should eq("")
    end

    it "renders the HTML correctly alongside toc generation" do
      markdown = "# Title\n\nParagraph text.\n\n## Subtitle"
      result = Amber::Markdown.to_html_with_toc(markdown)

      result[:html].should contain(%(<h1><a id="anchor-Title" class="anchor" href="#anchor-Title"></a>Title</h1>))
      result[:html].should contain("<p>Paragraph text.</p>")
      result[:html].should contain(%(<h2><a id="anchor-Subtitle" class="anchor" href="#anchor-Subtitle"></a>Subtitle</h2>))
    end

    context "at the boundary: formatted headings, inline code, and caller option isolation" do
      it "emits matching heading anchors and TOC links for formatted and inline-code headings" do
        markdown = "# **Bold** Title\n\n## *Em* `code` & \"Quote\""
        result = Amber::Markdown.to_html_with_toc(markdown)

        result[:html].should contain(%(id="anchor-Bold%20Title"))
        result[:toc].should contain(%(<a href="#anchor-Bold%20Title">Bold Title</a>))
        result[:html].should contain(%(id="anchor-Em%20code%20%26%20%22Quote%22"))
        result[:toc].should contain(%(<a href="#anchor-Em%20code%20%26%20%22Quote%22">Em code &amp; &quot;Quote&quot;</a>))
      end

      it "preserves caller options without mutating them when enabling heading anchors" do
        options = Amber::Markdown::Options.new(safe: true)
        result = Amber::Markdown.to_html_with_toc("# Title\n\n<script>x</script>", options)

        options.toc.should be_false
        result[:html].should contain(%(id="anchor-Title"))
        result[:html].should contain("<!-- raw HTML omitted -->")
      end
    end

    context "just past the boundary: empty heading with toc enabled" do
      it "renders the empty heading without crashing or emitting an empty anchor" do
        html = Amber::Markdown.to_html("# ", Amber::Markdown::Options.new(toc: true))
        html.should eq("<h1></h1>\n")
        html.includes?(%(id="anchor-")).should be_false

        result = Amber::Markdown.to_html_with_toc("# ")
        result[:html].should eq("<h1></h1>\n")
        result[:toc].should eq("")
      end
    end

    it "includes all heading levels in the toc" do
      markdown = "# H1\n\n## H2\n\n### H3\n\n#### H4\n\n##### H5\n\n###### H6"
      result = Amber::Markdown.to_html_with_toc(markdown)

      result[:toc].should contain(%(toc-level-1))
      result[:toc].should contain(%(toc-level-2))
      result[:toc].should contain(%(toc-level-3))
      result[:toc].should contain(%(toc-level-4))
      result[:toc].should contain(%(toc-level-5))
      result[:toc].should contain(%(toc-level-6))
    end
  end

  describe "toc option in Options" do
    it "generates anchor IDs in headings when toc is true" do
      options = Amber::Markdown::Options.new(toc: true)
      result = Amber::Markdown.to_html("# Hello", options)
      result.should contain(%(id="anchor-))
      result.should contain(%(class="anchor"))
    end
  end
end

describe Amber::Markdown::HTMLRenderer do
  describe "#heading" do
    it "renders heading anchors from full nested plain text when toc is enabled" do
      options = Amber::Markdown::Options.new(toc: true)
      document = Amber::Markdown::Parser.parse("# **Bold** `code` Title", options)
      renderer = Amber::Markdown::HTMLRenderer.new(options)
      html = renderer.render(document)

      html.should contain(%(id="anchor-Bold%20code%20Title"))
      html.should contain(%(href="#anchor-Bold%20code%20Title"))
    end

    context "at the boundary: multi-level headings with links, images, emphasis, and multiline breaks" do
      it "extracts link, image alt, emphasis, and multiline Setext plain text for anchors" do
        options = Amber::Markdown::Options.new(toc: true)
        source = "## [Docs](https://example.com) *Guide*\n\n# ![Logo](logo.png) Title\n\nLine 1\nLine 2\n==="
        document = Amber::Markdown::Parser.parse(source, options)
        renderer = Amber::Markdown::HTMLRenderer.new(options)
        html = renderer.render(document)

        html.should contain(%(id="anchor-Docs%20Guide"))
        html.should contain(%(id="anchor-Logo%20Title"))
        html.should contain(%(id="anchor-Line%201%20Line%202"))
      end
    end

    context "just past the boundary: empty heading with no child nodes" do
      it "skips emitting an empty anchor without raising" do
        options = Amber::Markdown::Options.new(toc: true)
        document = Amber::Markdown::Parser.parse("# ", options)
        renderer = Amber::Markdown::HTMLRenderer.new(options)
        html = renderer.render(document)

        html.should eq("<h1></h1>\n")
        html.includes?(%(id="anchor-")).should be_false
      end
    end
  end

  describe "#toc_entries" do
    it "lists the headings when the toc option is off" do
      options = Amber::Markdown::Options.new
      renderer = Amber::Markdown::HTMLRenderer.new(options)
      html = renderer.render(Amber::Markdown::Parser.parse("# *One* `two`\n\n# \n\n## Three", options))

      html.should eq("<h1><em>One</em> <code>two</code></h1>\n<h1></h1>\n<h2>Three</h2>\n")
      renderer.toc_entries.should eq([
        {level: 1, text: "One two", anchor: "One%20two"},
        {level: 2, text: "Three", anchor: "Three"},
      ])
    end

    it "reads a heading nested deeper than the stack allows a recursive walk" do
      # 8 MB of stack leaves about 40 bytes for each level. Each `*b` closes
      # the nearest open `*a `, so parsing stays linear.
      depth = 200_000
      options = Amber::Markdown::Options.new(toc: true)
      document = Amber::Markdown::Parser.parse("# #{"*a " * depth}x#{"*b" * depth}", options)
      renderer = Amber::Markdown::HTMLRenderer.new(options)
      html = renderer.render(document)

      # Compared as Bools, so a failure does not print megabytes of text.
      html.ends_with?("</em>b</em>b</h1>\n").should be_true
      (renderer.toc_entries.first[:text] == "#{"a " * depth}x#{"b" * depth}").should be_true
    end
  end

  describe "#generate_toc_html" do
    it "generates TOC links matching rendered heading anchors including inline code" do
      options = Amber::Markdown::Options.new(toc: true)
      document = Amber::Markdown::Parser.parse("# **Bold** `code` Title", options)
      renderer = Amber::Markdown::HTMLRenderer.new(options)
      html = renderer.render(document)
      toc = renderer.generate_toc_html

      html.should contain(%(id="anchor-Bold%20code%20Title"))
      toc.should eq(%(<ul class="toc">\n<li class="toc-level-1"><a href="#anchor-Bold%20code%20Title">Bold code Title</a></li>\n</ul>\n))
    end

    context "at the boundary: heading with HTML-special characters" do
      it "escapes text and percent-encoded anchors in TOC links" do
        options = Amber::Markdown::Options.new(toc: true)
        document = Amber::Markdown::Parser.parse("# A & B", options)
        renderer = Amber::Markdown::HTMLRenderer.new(options)
        renderer.render(document)
        toc = renderer.generate_toc_html

        toc.should contain(%(<a href="#anchor-A%20%26%20B">A &amp; B</a>))
      end
    end

    context "just past the boundary: only an empty heading in the document" do
      it "returns an empty TOC string" do
        options = Amber::Markdown::Options.new(toc: true)
        document = Amber::Markdown::Parser.parse("# ", options)
        renderer = Amber::Markdown::HTMLRenderer.new(options)
        renderer.render(document)

        renderer.generate_toc_html.should be_empty
      end
    end
  end
end
