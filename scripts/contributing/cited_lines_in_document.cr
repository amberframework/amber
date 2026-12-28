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
    CITATION = /(?:\A|[^\w\/.-])((?:\.\.\/|src\/amber|spec\/|docs\/|scripts\/)[\w.\/-]*\.(?:cr|md|yml|rb|sh|c)):(\d+(?:-\d+)?(?:,\d+(?:-\d+)?)*)/

    # The start of a link whose label begins with a citation path, up to the
    # target's opening parenthesis or the reference's opening bracket: the
    # whole label, the path, the rest of the label and the opener
    # (`[src/amber/a.cr:3-5](`, `` [`src/amber/a.cr`:3][ ``; the label or
    # its path may sit in backticks).
    CITED_LINK = /\[(`?((?:\.\.\/|src\/amber|spec\/|docs\/|scripts\/)[\w.\/-]*\.(?:cr|md|yml|rb|sh|c))`?:([^\]\n]*))\]([(\[])/

    # A label that is a citation, for a link reference definition whose own
    # label is the cite (`[src/amber/a.cr:3]: ../src/amber/a.cr#L3`).
    CITED_LABEL = /\A`?((?:\.\.\/|src\/amber|spec\/|docs\/|scripts\/)[\w.\/-]*\.(?:cr|md|yml|rb|sh|c))`?:(.*)\z/

    # A link reference definition line: up to three spaces, the label, then
    # its target and title (`[rfc-9112]: ../spec/a_spec.cr#L12 "title"`).
    LINK_DEFINITION = /\A {0,3}\[([^\]]+)\]:[ \t]*(.*)\z/

    # A fenced code block's opening or closing line: up to three spaces,
    # three or more backticks or tildes, then an info string (`crystal`),
    # which only an opening line may carry and which, after backticks,
    # holds no backtick. Links and definitions inside a
    # fence are code.
    CODE_FENCE = /\A {0,3}(`{3,}|~{3,})(.*)\z/

    # The reference of a full reference link, after its opening bracket and
    # up to the closing one (`[src/amber/a.cr:3][rfc-9112]`). Empty for a
    # collapsed link (`[src/amber/a.cr:3][]`).
    REFERENCE = /\A([^\]\n]*)\]/

    # A definition's target and optional double-quoted title, to the end of
    # its line.
    DEFINITION_TARGET_AND_TITLE = /\A([^\s()]*)(?:[ \t]+"([^"\\]*)")?[ \t]*\z/

    # The start of an absolute target: a URL scheme (`https:`, `ftp:`,
    # `mailto:`) or a scheme-relative `//`.
    ABSOLUTE_TARGET = /\A(?:[A-Za-z][A-Za-z0-9+.\-]*:|\/\/)/

    # An absolute target's scheme (when it has one), host, owner, repository
    # and the rest of its path (`https://github.com/amberframework/amber/blob/...`).
    URL_PARTS = /\A(?:([A-Za-z][A-Za-z0-9+.\-]*):)?\/\/([^\/]*)\/([^\/]*)\/([^\/]*)(.*)\z/

    # The rest of a GitHub URL into this repository: `/blob/`, one ref
    # segment (a commit, a tag or a branch with no slash), then the file.
    BLOB_PATH = /\A\/blob\/[^\/]+\/(.+)\z/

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

    # A link reference definition: its label as written, and the target
    # and title text after the colon.
    private record LinkDefinition, label : String, target_and_title : String

    @set_of_reported_problems = Set(String).new
    @line_count_by_path = {} of String => UInt32
    @list_of_lines_by_path = {} of String => Array(String)

    # Checks every citation in *document* against the files under *root*.
    def initialize(document : String, root : String)
      @root = File.realpath(root).rchop(File::SEPARATOR) + File::SEPARATOR
      list_of_seen_citations = Set(String).new
      document.scan(CITATION) do |match|
        path = match[1]
        lines = match[2]
        next unless list_of_seen_citations.add?("#{path}:#{lines}")
        check(path, lines)
      end
      blocks_of(document).each { |block| check_short_citations(block) }
      list_of_fenced_ranges = fenced_ranges_in(document)
      link_definition_by_reference = link_definitions_in(document, list_of_fenced_ranges)
      link_definition_by_reference.each_value do |definition|
        cited_label = CITED_LABEL.match(definition.label)
        next unless cited_label
        check_link(cited_label[1], cited_label[2], DEFINITION_TARGET_AND_TITLE.match(definition.target_and_title), UNREADABLE_TARGET_OR_TITLE)
      end
      document.scan(CITED_LINK) do |match|
        next if list_of_fenced_ranges.any?(&.includes?(match.byte_begin(0)))
        link_start = match.byte_end(0)
        line_end = document.byte_index('\n', link_start) || document.bytesize
        rest_of_line = document.byte_slice(link_start, line_end - link_start)
        if match[4] == "("
          check_link(match[2], match[3], TARGET_AND_TITLE.match(rest_of_line), UNREADABLE_TARGET_OR_TITLE)
        else
          check_reference_link(match[1], match[2], match[3], rest_of_line, link_definition_by_reference)
        end
      end
    end

    UNREADABLE_TARGET_OR_TITLE = %(the link's target or title cannot be read (write the title in double quotes, holding no " or \\))

    # The byte ranges of *document*'s fenced code blocks, fence lines
    # included. A fence opens on a backtick or tilde fence line, which may
    # carry an info string, and closes on a bare fence line of the same
    # character at least as long; an unclosed fence runs to the end.
    private def fenced_ranges_in(document : String) : Array(Range(Int32, Int32))
      list_of_fenced_ranges = [] of Range(Int32, Int32)
      opened_fence : String? = nil
      opened_at = 0
      line_start = 0
      document.each_line(chomp: false) do |line|
        fence_match = CODE_FENCE.match(line.chomp)
        # A backtick fence's info string holds no backtick (CommonMark 4.5),
        # so "```x``` is inline code" is a paragraph line, not a fence.
        fence_match = nil if fence_match && fence_match[1].starts_with?('`') && fence_match[2].includes?('`')
        open_fence = opened_fence
        if open_fence.nil?
          if fence_match
            opened_fence = fence_match[1]
            opened_at = line_start
          end
        elsif fence_match && fence_match[2].strip.empty? && fence_match[1].starts_with?(open_fence)
          list_of_fenced_ranges << (opened_at...line_start + line.bytesize)
          opened_fence = nil
        end
        line_start += line.bytesize
      end
      list_of_fenced_ranges << (opened_at...line_start) if opened_fence
      list_of_fenced_ranges
    end

    # Every link reference definition in *document* outside fenced code
    # blocks, by its reference: the label with case and runs of white space
    # folded, as CommonMark matches them. The first definition of a
    # reference wins.
    private def link_definitions_in(document : String, list_of_fenced_ranges : Array(Range(Int32, Int32))) : Hash(String, LinkDefinition)
      link_definition_by_reference = {} of String => LinkDefinition
      line_start = 0
      document.each_line(chomp: false) do |line|
        inside_fence = list_of_fenced_ranges.any?(&.includes?(line_start))
        line_start += line.bytesize
        next if inside_fence
        definition = LINK_DEFINITION.match(line.chomp)
        next unless definition
        link_definition_by_reference.put_if_absent(reference_of(definition[1])) do
          LinkDefinition.new(definition[1], definition[2])
        end
      end
      link_definition_by_reference
    end

    private def reference_of(label : String) : String
      label.downcase.split.join(' ')
    end

    # Checks a full or collapsed reference link through its definition.
    # *rest_of_line* starts after the reference's opening bracket.
    private def check_reference_link(whole_label : String, path : String, label_rest : String, rest_of_line : String,
                                     link_definition_by_reference : Hash(String, LinkDefinition)) : Nil
      reference_match = REFERENCE.match(rest_of_line)
      unless reference_match
        check_link(path, label_rest, nil, "the link's reference cannot be read (close it on the label's line)")
        return
      end
      reference = reference_match[1].empty? ? whole_label : reference_match[1]
      definition = link_definition_by_reference[reference_of(reference)]?
      unless definition
        check_link(path, label_rest, nil, "the link's reference [#{reference}] has no definition")
        return
      end
      check_link(path, label_rest, DEFINITION_TARGET_AND_TITLE.match(definition.target_and_title), UNREADABLE_TARGET_OR_TITLE)
    end

    private def report(problem : String) : Nil
      @list_of_problems << problem if @set_of_reported_problems.add?(problem)
    end

    # Reports a link the checker cannot read, a target that names another
    # file or repository, an anchor that names other lines than the label,
    # and a title missing from the label's first line. *link_match* holds the
    # target and the title, or is nil when they could not be read, which
    # *unreadable_problem* then names. The label's lines go through `check`
    # too, since a label with the backtick before the colon is no plain
    # citation.
    private def check_link(path : String, label_rest : String, link_match : Regex::MatchData?, unreadable_problem : String) : Nil
      label_lines = label_rest.rchop('`')
      label = "#{path}:#{label_lines}"
      label_match = LABEL_LINES.match(label_rest)
      unless label_match
        report("#{label}: the link's label is not one line or one range, so the link cannot be read")
        return
      end
      full_path = check(path, label_lines)
      unless link_match
        report("#{label}: #{unreadable_problem}")
        return
      end
      target = link_match[1]
      target_path, anchor_separator, anchor = target.partition('#')
      check_target_path(label, path, target, target_path.partition('?')[0])
      label_first = label_match[1].to_u32?
      label_last_text = label_match[2]?
      label_last = label_last_text ? label_last_text.to_u32? : label_first
      # A line number past UInt32::MAX is already reported by `check`.
      return unless label_first && label_last
      check_anchor(label, label_first, label_last, anchor) unless anchor_separator.empty?
      check_title(full_path, label, label_first, link_match[2]?) if full_path
    end

    # A relative target names the label's path (or ends with `/` and it). An
    # absolute one is a GitHub URL into this repository (scheme `https`,
    # `http` or none, host and names in any letter case) whose path after
    # `blob/` and one ref segment is exactly the label's; any other scheme,
    # host or repository is another repository. Browsers read a backslash
    # in a URL as a slash, so `\\github.com/...` and `/\github.com/...` are
    # scheme-relative too: the target is compared with every backslash
    # turned into a slash.
    private def check_target_path(label : String, path : String, target : String, written_path : String) : Nil
      target_path = written_path.gsub('\\', '/')
      if ABSOLUTE_TARGET.matches?(target_path)
        url_parts = URL_PARTS.match(target_path)
        unless url_parts && this_repository?(url_parts)
          report("#{label}: the link's target #{target} names another repository")
          return
        end
        blob_path = BLOB_PATH.match(url_parts[5])
        unless blob_path && blob_path[1] == path
          report("#{label}: the link's target #{target} names another file")
        end
        return
      end
      unless target_path == path || target_path.ends_with?("/#{path}")
        report("#{label}: the link's target #{target} names another file")
      end
    end

    private def this_repository?(url_parts : Regex::MatchData) : Bool
      scheme = url_parts[1]?
      scheme_is_web = scheme.nil? || {"http", "https"}.includes?(scheme.downcase)
      scheme_is_web && url_parts[2].downcase == "github.com" &&
        url_parts[3].downcase == "amberframework" && url_parts[4].downcase == "amber"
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

    private def check_title(full_path : String, label : String, line_number : UInt32, title : String?) : Nil
      return unless title && line_number > 0
      list_of_lines = @list_of_lines_by_path.put_if_absent(full_path) { File.read_lines(full_path) }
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
    private def check_short_citations(block : String) : Nil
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
        # A problem the full cite of the same lines already gave is not
        # reported again (`report`).
        check(path, lines) if CHECKED_PATH.matches?(path)
      end
    end

    # Counts and titles must read the same file. A directory symlink can
    # lead outside the checkout even when the citation contains no "..".
    private def check(path : String, lines : String) : String?
      if path.split('/').includes?("..")
        report("#{path}:#{lines}: the path leaves the repository")
        return
      end
      candidate = File.join(@root, path)
      unless File.file?(candidate)
        report("#{path}:#{lines}: no such file at this commit")
        return
      end
      full_path = File.realpath(candidate)
      unless full_path.starts_with?(@root)
        report("#{path}:#{lines}: the path leaves the repository")
        return
      end
      check_spans(path, lines, line_count_of(full_path))
      full_path
    end

    private def check_spans(path : String, lines : String, line_count : UInt32) : Nil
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

    private def line_count_of(full_path : String) : UInt32
      @line_count_by_path.put_if_absent(full_path) do
        line_count = 0_u32
        File.each_line(full_path) { line_count += 1 }
        line_count
      end
    end
  end
end
