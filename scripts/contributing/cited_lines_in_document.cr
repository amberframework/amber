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
  #
  # A Markdown link whose label is a citation and whose target carries an
  # `#L` anchor (`[spec/a_spec.cr:12](../spec/a_spec.cr#L12 "example name")`)
  # is checked twice more: the anchor names the label's first line, and the
  # link's title, when it has one, is on that line. A merge that moves the
  # example otherwise leaves a label that reads right and a link that lands
  # on other code.
  class CitedLinesInDocument
    # The first group keeps a path from starting in the middle of a longer
    # one (`lib/x/src/a.cr`); Mica has no lookbehind, so it is matched, not asserted.
    CITATION = /(?:\A|[^\w\/.-])((?:src\/amber|spec\/|docs\/|scripts\/)[\w.\/-]*\.(?:cr|md|yml|rb|sh|c)):(\d+(?:-\d+)?(?:,\d+(?:-\d+)?)*)/

    # The label citation, the anchor's first line and the optional title of
    # a link such as `[src/amber/a.cr:3-5](../src/amber/a.cr#L3-L5 "title")`.
    LINKED_CITATION = /\[`?((?:src\/amber|spec\/|docs\/|scripts\/)[\w.\/-]*\.(?:cr|md|yml|rb|sh|c)):(\d+)(?:-\d+)?`?\]\([^)\s#]*#L(\d+)(?:-L\d+)?(?:\s+"([^"]*)")?\)/

    getter list_of_problems : Array(String) = [] of String

    @line_count_by_path = {} of String => UInt32?
    @list_of_lines_by_path = {} of String => Array(String)?

    # Checks every citation in *document* against the files under *root*.
    def initialize(document : String, @root : String)
      list_of_seen_citations = Set(String).new
      document.scan(CITATION) do |match|
        path = match[1]
        lines = match[2]
        next unless list_of_seen_citations.add?("#{path}:#{lines}")
        check(path, lines)
      end
      list_of_seen_links = Set(String).new
      document.scan(LINKED_CITATION) do |match|
        next unless list_of_seen_links.add?(match[0])
        check_link(match[1], match[2], match[3], match[4]?)
      end
    end

    # Reports an anchor that names another line than the label, and a title
    # missing from the cited line. A label line the file lacks is already
    # reported by `check`.
    private def check_link(path : String, label_line : String, anchor_line : String, title : String?) : Nil
      if anchor_line != label_line
        @list_of_problems << "#{path}:#{label_line}: the link's anchor #L#{anchor_line} names another line"
      end
      return unless title
      line_number = label_line.to_u32?
      return unless line_number && line_number > 0
      list_of_lines = list_of_lines_of(path)
      return unless list_of_lines
      cited_line = list_of_lines[line_number - 1]?
      return unless cited_line
      unless cited_line.includes?(title)
        @list_of_problems << "#{path}:#{label_line}: the link's title \"#{title}\" is not on that line"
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

    private def list_of_lines_of(path : String) : Array(String)?
      @list_of_lines_by_path.put_if_absent(path) do
        full_path = File.join(@root, path)
        next nil if path.split('/').includes?("..") || !File.file?(full_path)
        File.read_lines(full_path)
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
