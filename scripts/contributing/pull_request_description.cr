require "./description_section"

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

    def initialize(text : String)
      @text_without_comments = remove_comments(text)
      read_sections(@text_without_comments)
    end

    # Returns the section whose heading is *heading* (case ignored), or nil.
    def section_named?(heading : String) : DescriptionSection?
      list_of_sections.find { |section| section.heading.compare(heading, case_insensitive: true) == 0 }
    end

    private def read_sections(text : String) : Nil
      heading = nil
      body = [] of String
      inside_a_code_fence = false
      text.each_line(chomp: true) do |line|
        inside_a_code_fence = !inside_a_code_fence if line.lstrip.starts_with?("```")
        if !inside_a_code_fence && line.starts_with?("## ")
          @list_of_sections << DescriptionSection.new(heading, body.join('\n')) if heading
          heading = line.lchop("## ").strip
          body = [] of String
        else
          body << line
        end
      end
      @list_of_sections << DescriptionSection.new(heading, body.join('\n')) if heading
    end

    private def remove_comments(text : String) : String
      String.build do |kept|
        position = 0
        while start = text.index("<!--", position)
          kept << text[position...start]
          finish = text.index("-->", start)
          # An unclosed comment hides the rest of the text, as it does on GitHub.
          unless finish
            position = text.size
            break
          end
          position = finish + 3
        end
        kept << text[position..] if position < text.size
      end
    end
  end
end
