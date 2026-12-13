require "./description_section"
require "./contributor_markdown"

module Contributing
  # A pull request description (or the template it was written from), read
  # as its `## ` sections. HTML comments are removed first, so the template's
  # instructions never count as content.
  #
  # ```
  # description = Contributing::PullRequestDescription.new(body)
  # description.section_named?("Scope").try(&.normalized_body) # => "additive"
  # ```
  class PullRequestDescription
    getter list_of_sections : Array(DescriptionSection) = [] of DescriptionSection

    # The whole description with HTML comments removed.
    getter text_without_comments : String

    # Only prose outside examples can link an issue or request an exemption.
    getter actionable_text : String
    getter reason_lines : String

    def initialize(text : String)
      markdown = ContributorMarkdown.new(text)
      @text_without_comments = markdown.text_without_comments
      @actionable_text = markdown.actionable_text
      @reason_lines = markdown.reason_lines
      read_sections(markdown)
    end

    # Returns the section whose heading is *heading* (case ignored), or nil.
    def section_named?(heading : String) : DescriptionSection?
      list_of_sections.find { |section| section.heading.compare(heading, case_insensitive: true) == 0 }
    end

    private def read_sections(markdown : ContributorMarkdown) : Nil
      heading = nil
      body = [] of String
      markdown.each_line do |line, actionable|
        if actionable && line.starts_with?("## ")
          @list_of_sections << DescriptionSection.new(heading, body.join('\n')) if heading
          heading = line.lchop("## ").strip
          body = [] of String
        else
          body << line
        end
      end
      @list_of_sections << DescriptionSection.new(heading, body.join('\n')) if heading
    end
  end
end
