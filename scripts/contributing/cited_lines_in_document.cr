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
  # `src/http/common.cr`, name Crystal's stdlib and are left alone. A short
  # cite (`request_loop.cr:566`) is checked as a cite of the full path of
  # that file name in its table row or paragraph, and reported when the
  # row or paragraph names no such file.
  #
  # A Markdown link whose label is a citation
  # (`[spec/a_spec.cr:12-14](../spec/a_spec.cr#L12-L14 "example name")`) is
  # checked three more ways: its target names the label's file, its `#L`
  # anchor, when it has one, names the label's line or range with both ends,
  # and its title, when it has one, is on the label's first line. A merge that
  # moves the example otherwise leaves a label that reads right and a link
  # that lands on other code. A link the checker cannot read (a label that is
  # not one line or one range, a title outside double quotes or holding
  # `\"`, an anchor such as `#L12-14`) is reported, never skipped.
  class CitedLinesInDocument
    # The first group keeps a path from starting in the middle of a longer
    # one (`lib/x/src/a.cr`); Mica has no lookbehind, so it is matched, not asserted.
    CITATION = /(?:\A|[^\w\/.-])((?:src\/amber|spec\/|docs\/|scripts\/)[\w.\/-]*\.(?:cr|md|yml|rb|sh|c)):(\d+(?:-\d+)?(?:,\d+(?:-\d+)?)*)/

    # The start of a link whose label begins with a citation path, up to the
    # target's opening parenthesis: the path, then the rest of the label
    # (`[src/amber/a.cr:3-5](`, the label may sit in backticks).
    CITED_LINK = /\[`?((?:src\/amber|spec\/|docs\/|scripts\/)[\w.\/-]*\.(?:cr|md|yml|rb|sh|c)):([^\]\n]*)\]\(/

    # The rest of a cite link's label: one line or one range, and the closing
    # backtick when the label opened with one.
    LABEL_LINES = /\A(\d+)(?:-(\d+))?`?\z/

    # What follows the opening parenthesis, on the same line: the target with
    # no spaces or parentheses, an optional title in double quotes that holds
    # no `"` or backslash, and the closing parenthesis.
    TARGET_AND_TITLE = /\A([^\s()]*)(?:[ \t]+"([^"\\]*)")?\)/

    # A GitHub line anchor: one line (`L3`) or a range (`L3-L5`).
    LINE_ANCHOR = /\AL(\d+)(?:-L(\d+))?\z/

    # A short cite such as `request_loop.cr:566`: a bare Crystal file name,
    # then lines as in `CITATION`. It names the file of that name whose full
    # path its table row or paragraph gives.
    SHORT_CITATION = /(?:\A|[^\w\/.-])(\w+\.cr):(\d+(?:-\d+)?(?:,\d+(?:-\d+)?)*)/

    # A path with at least one folder, cited or not, that a short cite of
    # the same file name resolves to (`src/amber/a.cr`, `lib/mica/src/b.cr`,
    # `<stdlib>/socket/address.cr`).
    FULL_PATH = /(?:\A|[^\w\/.<>-])([\w.<>-]*\/[\w.\/-]*\.cr)/

    # The paths whose lines are checked; others, such as Crystal's stdlib or
    # a shard under `lib/`, are not in this checkout.
    CHECKED_PATH = /\A(?:src\/amber|spec\/|docs\/|scripts\/)/

    getter list_of_problems : Array(String) = [] of String

    @set_of_reported_problems = Set(String).new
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
      blocks_of(document).each { |block| check_short_citations(block, list_of_seen_citations) }
      document.scan(CITED_LINK) do |match|
        link_start = match.byte_end(0)
        line_end = document.byte_index('\n', link_start) || document.bytesize
        check_link(match[1], match[2], document.byte_slice(link_start, line_end - link_start))
      end
    end

    private def report(problem : String) : Nil
      @list_of_problems << problem if @set_of_reported_problems.add?(problem)
    end

    # Reports a link the checker cannot read, a target that names another
    # file, an anchor that names other lines than the label, and a title
    # missing from the label's first line. A label line the file lacks is
    # already reported by `check`. *rest_of_line* starts after the link's `(`.
    private def check_link(path : String, label_rest : String, rest_of_line : String) : Nil
      label = "#{path}:#{label_rest.rchop('`')}"
      label_match = LABEL_LINES.match(label_rest)
      unless label_match
        report("#{label}: the link's label is not one line or one range, so the link cannot be read")
        return
      end
      link_match = TARGET_AND_TITLE.match(rest_of_line)
      unless link_match
        report(%(#{label}: the link's target or title cannot be read (write the title in double quotes, holding no " or \\)))
        return
      end
      target = link_match[1]
      target_path, anchor_separator, anchor = target.partition('#')
      target_path = target_path.partition('?')[0]
      unless target_path == path || target_path.ends_with?("/#{path}")
        report("#{label}: the link's target #{target} names another file")
      end
      label_first = label_match[1].to_u32?
      label_last_text = label_match[2]?
      label_last = label_last_text ? label_last_text.to_u32? : label_first
      # A line number past UInt32::MAX is already reported by `check`.
      return unless label_first && label_last
      check_anchor(label, label_first, label_last, anchor) unless anchor_separator.empty?
      check_title(path, label, label_first, link_match[2]?)
    end

    private def check_anchor(label : String, label_first : UInt32, label_last : UInt32, anchor : String) : Nil
      anchor_match = LINE_ANCHOR.match(anchor)
      unless anchor_match
        report("#{label}: the link's anchor ##{anchor} names no line, so the link cannot be read")
        return
      end
      anchor_first = anchor_match[1].to_u32?
      anchor_last_text = anchor_match[2]?
      anchor_last = anchor_last_text ? anchor_last_text.to_u32? : anchor_first
      unless anchor_first == label_first && anchor_last == label_last
        report("#{label}: the link's anchor ##{anchor} names other lines")
      end
    end

    private def check_title(path : String, label : String, line_number : UInt32, title : String?) : Nil
      return unless title && line_number > 0
      list_of_lines = list_of_lines_of(path)
      return unless list_of_lines
      cited_line = list_of_lines[line_number - 1]?
      return unless cited_line
      unless cited_line.includes?(title)
        report(%(#{label}: the link's title "#{title}" is not on that line))
      end
    end

    # The table rows and paragraphs of *document*: each line that starts a
    # table row (`|`) alone, and each run of other non-blank lines together.
    private def blocks_of(document : String) : Array(String)
      list_of_blocks = [] of String
      list_of_paragraph_lines = [] of String
      document.each_line do |line|
        if line.blank? || line.lstrip.starts_with?('|')
          list_of_blocks << list_of_paragraph_lines.join('\n') unless list_of_paragraph_lines.empty?
          list_of_paragraph_lines.clear
          list_of_blocks << line unless line.blank?
        else
          list_of_paragraph_lines << line
        end
      end
      list_of_blocks << list_of_paragraph_lines.join('\n') unless list_of_paragraph_lines.empty?
      list_of_blocks
    end

    # Checks each short cite in *block* as a cite of the one full path of
    # the same file name in *block*, before or after it. A short cite that
    # matches two different paths there could name either, so it is
    # reported rather than guessed.
    private def check_short_citations(block : String, list_of_seen_citations : Set(String)) : Nil
      list_of_full_paths = Set(String).new
      block.scan(FULL_PATH) { |match| list_of_full_paths << match[1] }
      block.scan(SHORT_CITATION) do |match|
        name = match[1]
        lines = match[2]
        list_of_named_paths = list_of_full_paths.select { |full_path| File.basename(full_path) == name }
        if list_of_named_paths.empty?
          report "#{name}:#{lines}: names no file in its row or paragraph"
          next
        end
        if list_of_named_paths.size > 1
          report "#{name}:#{lines}: the short cite matches more than one file in its row or paragraph " \
                 "(#{list_of_named_paths.join(", ")}); write its full path"
          next
        end
        path = list_of_named_paths.first
        next unless CHECKED_PATH.matches?(path) && list_of_seen_citations.add?("#{path}:#{lines}")
        check(path, lines)
      end
    end

    private def check(path : String, lines : String) : Nil
      if path.split('/').includes?("..")
        report("#{path}:#{lines}: the path leaves the repository")
        return
      end
      line_count = line_count_of(path)
      unless line_count
        report("#{path}:#{lines}: no such file at this commit")
        return
      end
      lines.split(',').each do |span|
        first_text, _, last_text = span.partition('-')
        first = first_text.to_u32?
        last = last_text.empty? ? first : last_text.to_u32?
        if first.nil? || last.nil?
          report("#{path}:#{span}: the line number is larger than any file holds")
        elsif first == 0 || last == 0
          report("#{path}:#{span}: line numbers start at 1")
        elsif last < first
          report("#{path}:#{span}: the range ends before it starts")
        elsif last > line_count
          report("#{path}:#{span}: the file has #{line_count} lines")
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
