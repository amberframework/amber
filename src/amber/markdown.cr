require "./markdown/html_entities"
require "./markdown/utils"
require "./markdown/node"
require "./markdown/rule"
require "./markdown/options"
require "./markdown/renderer"
require "./markdown/parser"

module Amber
  module Markdown
    # Renders Markdown *source* to HTML using *options*.
    def self.to_html(source : String, options : Options = Options.new) : String
      return "" if source.empty?

      document = Parser.parse(source, options)
      renderer = HTMLRenderer.new(options)
      renderer.render(document)
    end

    # Renders Markdown *source* to HTML and generates a table of contents.
    # Returns a named tuple with `:html` and `:toc` keys where `:toc` is a
    # `<ul>` list linking to the heading anchors emitted in `:html`.
    def self.to_html_with_toc(source : String, options : Options = Options.new) : {html: String, toc: String}
      return {html: "", toc: ""} if source.empty?

      toc_options = if options.toc
                      options
                    else
                      copy = options.dup
                      copy.toc = true
                      copy
                    end

      document = Parser.parse(source, toc_options)
      renderer = HTMLRenderer.new(toc_options)
      html = renderer.render(document)
      toc = renderer.generate_toc_html

      {html: html, toc: toc}
    end
  end
end
