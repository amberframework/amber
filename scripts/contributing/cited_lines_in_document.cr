module Contributing
  # Finds the `path:line` citations in a Markdown document (a pull request
  # description, docs/rfc-map.md) that do not exist in a checkout: a file
  # that is gone, a line past the end of its file, line 0, or a range that
  # ends before it starts. A merge from v2-dev shifts line numbers, and a
  # boundary table that cites the wrong example proves nothing.
  #
  # A citation is a path under src/amber, spec/, docs/ or scripts/ ending
  # in a known extension, then `:` and a line (`:42`), a range (`:42-50`)
  # or a comma list of either (`:42,50-52`). Other `src/` paths, such as
  # `src/http/common.cr`, name Crystal's stdlib and are left alone.
  class CitedLinesInDocument
    # The first group keeps a path from starting in the middle of a longer
    # one (`lib/x/src/a.cr`); Mica has no lookbehind, so it is matched, not asserted.
    CITATION = /(?:\A|[^\w\/.-])((?:src\/amber|spec\/|docs\/|scripts\/)[\w.\/-]*\.(?:cr|md|yml|rb|sh|c)):(\d+(?:-\d+)?(?:,\d+(?:-\d+)?)*)/

    getter list_of_problems : Array(String) = [] of String

    @line_count_by_path = {} of String => UInt32?

    # Checks every citation in *document* against the files under *root*.
    def initialize(document : String, @root : String)
      list_of_seen_citations = Set(String).new
      document.scan(CITATION) do |match|
        path = match[1]
        lines = match[2]
        next unless list_of_seen_citations.add?("#{path}:#{lines}")
        check(path, lines)
      end
    end

    private def check(path : String, lines : String) : Nil
      if path.split('/').includes?("..")
        @list_of_problems << "#{path}:#{lines}: the path leaves the repository"
        return
      end
      line_count = line_count_of(path)
      unless line_count
        @list_of_problems << "#{path}:#{lines}: no such file at this commit"
        return
      end
      lines.split(',').each do |span|
        first_text, _, last_text = span.partition('-')
        first = first_text.to_u32?
        last = last_text.empty? ? first : last_text.to_u32?
        if first.nil? || last.nil?
          @list_of_problems << "#{path}:#{span}: the line number is larger than any file holds"
        elsif first == 0 || last == 0
          @list_of_problems << "#{path}:#{span}: line numbers start at 1"
        elsif last < first
          @list_of_problems << "#{path}:#{span}: the range ends before it starts"
        elsif last > line_count
          @list_of_problems << "#{path}:#{span}: the file has #{line_count} lines"
        end
      end
    end

    private def line_count_of(path : String) : UInt32?
      @line_count_by_path.put_if_absent(path) do
        full_path = File.join(@root, path)
        next nil unless File.file?(full_path)
        line_count = 0_u32
        File.each_line(full_path) { line_count += 1 }
        line_count
      end
    end
  end
end
