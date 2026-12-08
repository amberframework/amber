module Contributing
  # The paths SECURITY.md lists under "Paths that always get a maintainer's
  # review": every `code span` on a bullet of that section that looks like
  # a path. `dir/**` covers every file below `dir`; `*` matches within one
  # path segment.
  class AlwaysReviewedPaths
    SECTION_HEADING = "## Paths that always get a maintainer's review"

    getter list_of_patterns : Array(String) = [] of String

    def initialize(security_policy : String)
      inside_the_section = false
      security_policy.each_line(chomp: true) do |line|
        if line.starts_with?("## ")
          inside_the_section = line.strip == SECTION_HEADING
          next
        end
        next unless inside_the_section && line.lstrip.starts_with?("- ")
        line.scan(/`([^`]+)`/) do |match|
          pattern = match[1]
          next unless looks_like_a_path?(pattern)
          @list_of_patterns << pattern unless @list_of_patterns.includes?(pattern)
        end
      end
    end

    # Returns the paths in *list_of_paths* that a listed pattern covers.
    def list_of_paths_covered(list_of_paths : Array(String)) : Array(String)
      list_of_paths.select { |path| covers?(path) }
    end

    # Returns true when a listed pattern covers *path*.
    def covers?(path : String) : Bool
      list_of_patterns.any? { |pattern| pattern_covers?(pattern, path) }
    end

    private def pattern_covers?(pattern : String, path : String) : Bool
      if pattern.ends_with?("/**")
        path.starts_with?(pattern.rchop("**"))
      elsif pattern.includes?('*')
        File.match?(pattern, path)
      else
        path == pattern
      end
    end

    # A path has a dot or a slash and no spaces; `ai_docs` (a key, not a
    # file) is left out.
    private def looks_like_a_path?(text : String) : Bool
      (text.includes?('/') || text.includes?('.')) && !text.includes?(' ')
    end
  end
end
