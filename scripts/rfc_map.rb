# frozen_string_literal: true

# Run from the repository root. docs/rfc-map.md explains when to use each command:
#   ruby scripts/rfc_map.rb                  generate both outputs
#   ruby scripts/rfc_map.rb --check          verify them without writing
#   ruby scripts/rfc_map.rb --move-links     follow recorded examples to their new lines, then generate
#   ruby scripts/rfc_map.rb --accept SPEC:LINE...  record the example now on that line, then generate
require "json"
require "open3"

class RfcMap
  MAP = "docs/rfc-map.md"
  JSON_MAP = "docs/rfc-map.json"
  HEADER = "| Feature | RFC section | Source | Specs | Limits | Boundary-tested | Gap issue |"
  DIVIDER = "|---|---|---|---|---|---|---|"
  START = "<!-- RFC counts -->"
  FINISH = "<!-- End RFC counts -->"
  STATES = %w[yes partial no n/a].freeze
  BOUNDARY_START = "<!-- BEGIN RFC 9112 boundaries -->"
  BOUNDARY_FINISH = "<!-- END RFC 9112 boundaries -->"
  BOUNDARY_HEADER = "| Input | Valid range | Source of the limit | Smallest valid | Largest valid | " \
                    "One step outside each, and the exact error asserted |"
  BOUNDARY_DIVIDER = "|---|---|---|---|---|---|"
  # The rows that prove a response to HEAD and a 304 end at their headers.
  REQUIRED_BOUNDARIES = { "HEAD" => "HEAD responses", "304" => "HTTP/1.1 bodyless framing" }.freeze
  REFERENCE = %r{spec/[\w./-]+_spec\.cr:[1-9]\d*}
  # A link up to its line anchor. Boundary links add the example's title.
  LINK = %r{\[(spec/[\w./-]+_spec\.cr):([1-9]\d*)\]\(\.\./\1#L\2}
  CITE = /\A#{LINK}\)\z/
  BOUNDARY_LINK = /#{LINK}(?: "[^"\\]*")?\)/
  # A block needs `do` or `{`. A symbol before a space is an operator: `context = value`.
  BLOCK = /\A(\s*)(it|describe|context)\s+(?![^\w\s"(]+\s)(\S.*(?:\sdo\b|\{).*)/
  BLOCK_END = /\A(\s*)end\b/
  # A Crystal string literal, with any strings inside its interpolations.
  STRING = /(?<string>"(?>\\.|\#\{\g<code>*\}|[^"\\])*"){0}(?<code>\g<string>|\{\g<code>*\}|[^{}"]){0}\A\g<string>/
  ISSUE_LINK = %r{\[#([1-9]\d*)\]\(https://github\.com/amberframework/amber/issues/\1\)}
  ISSUE = /\A#{ISSUE_LINK}\z/
  RECORD = %r{\A\[[^\]]+\]\((decisions/\d{4}-[a-z0-9-]+\.md)\)\z}

  def initialize(&issue_lookup)
    @issue_lookup = issue_lookup || method(:open_issue?)
  end

  def run(check: false, move_links: false, accept: [])
    markdown, json = render(File.read(MAP), move_links: move_links, accept: accept)
    { MAP => markdown, JSON_MAP => json }.each do |path, content|
      if check
        next if File.file?(path) && File.read(path) == content

        raise ArgumentError, "#{path} is stale. Run ruby scripts/rfc_map.rb"
      end
      File.write(path, content)
    end
    # Links that --move-links could not follow keep their line and their record.
    raise ArgumentError, @unmoved.join("\n") unless @unmoved.empty?
  end

  def render(text, move_links: false, accept: [])
    require_section(text, START, FINISH, "counts")
    @move_links = move_links
    @accept = accept
    @moves = {}
    @unmoved = []
    @recorded = recorded_examples
    # A renamed row keeps the records of the rows that left the map.
    names = text.scan(/^\| (.+?) \| /).flatten
    @recorded_for_renamed = @recorded.reject { |name, _| names.include?(name) }.values.reduce({}, :merge)

    # Each render checks the current files and issue states once per unique target.
    @specs = {}
    @issues = {}
    rows = features(text)
    boundary_rows = boundaries(text)
    text = with_moved_links(text)
    prefix, _, rest = text.partition(START)
    body = rest.partition(FINISH).last
    [prefix + summary(rows) + body,
     JSON.pretty_generate({ features: rows, boundaries: boundary_rows }) + "\n"]
  end

  private

  def require_section(text, start, finish, name)
    return if text.scan(start).size == 1 && text.scan(finish).size == 1 && text.index(start) < text.index(finish)

    raise ArgumentError, "expected one #{name} section"
  end

  # The examples of the last generation: row name => { "path:line" => example }.
  def recorded_examples
    return {} unless File.file?(JSON_MAP)

    map = JSON.parse(File.read(JSON_MAP))
    refuse_recorded_examples unless map.is_a?(Hash)
    rows = recorded_rows(map["features"], "feature") + recorded_rows(map["boundaries"], "input")
    rows.each_with_object({}) { |(name, evidence), all| all[name] = all.fetch(name, {}).merge(evidence) }
  rescue JSON::ParserError
    refuse_recorded_examples
  end

  # Every row has a name and its examples: "path:line" => example, all of them text.
  def recorded_rows(rows, name)
    refuse_recorded_examples unless rows.is_a?(Array) && rows.all?(Hash)
    rows.map do |row|
      evidence = row["evidence"]
      refuse_recorded_examples unless row[name].is_a?(String) && evidence.is_a?(Hash) && evidence.values.all?(String)
      [row[name], evidence]
    end
  end

  def refuse_recorded_examples
    raise ArgumentError, "#{JSON_MAP} does not hold the recorded examples. " \
                         "Restore it from v2-dev, then run ruby scripts/rfc_map.rb"
  end

  def open_issue?(number)
    output, status = Open3.capture2("gh", "api", "repos/amberframework/amber/issues/#{number}",
                                   "--jq", '.state == "open" and (.pull_request == null)')
    raise ArgumentError, "could not check issue ##{number}" unless status.success?

    output.strip == "true"
  end

  def require_open_issue(number)
    @issues[number] ||= @issue_lookup.call(number)
    raise ArgumentError, "expected open issue ##{number}" unless @issues[number]
  end

  def gap_reference(status, gap)
    return nil if gap == "-" && %w[yes n/a].include?(status)

    if (issue = ISSUE.match(gap))
      require_open_issue(issue[1])
      return issue[1].to_i
    end
    if (record = RECORD.match(gap))
      path = "docs/#{record[1]}"
      return path if File.file?(path)
    end
    raise ArgumentError, "missing decision or open issue for #{status}: #{gap}"
  end

  def read_spec(path)
    outside = "outside spec directory: #{path}"
    raise ArgumentError, outside if path.split("/").include?("..")

    # Compare with the literal checkout directory, even if spec itself is a symlink.
    resolved = File.realpath(path)
    raise ArgumentError, outside unless resolved.start_with?(File.join(Dir.pwd, "spec/"))
    raise ArgumentError, "missing spec file: #{path}" unless File.file?(resolved)

    examples_in(File.readlines(resolved, chomp: true))
  rescue Errno::ENOENT, Errno::ENOTDIR
    raise ArgumentError, "missing spec file: #{path}"
  end

  # Names each `it` and `describe` by its title as written and the titles of
  # the open blocks around it. In formatted Crystal a block ends at the `end`
  # with its own indentation.
  def examples_in(lines)
    blocks = []
    lines.each.with_index(1).with_object({}) do |(line, number), examples|
      if (finish = BLOCK_END.match(line))
        blocks.pop while blocks.any? && blocks.last.first >= finish[1].size
      end
      next unless (match = BLOCK.match(line))

      indent, kind, rest = match.captures
      title = STRING.match(rest)&.to_s&.slice(1..-2) || rest.sub(/\s+do\b.*/, "")
      examples[number] = [*blocks.map(&:last), title].join(" > ") unless kind == "context"
      blocks << [indent.size, title] unless kind == "it"
    end
  end

  # Compares each cited line with its recorded example. Returns the examples by
  # reference, with the new line for each link that --move-links can follow.
  def evidence(name, references, number)
    recorded = @recorded.fetch(name, @recorded_for_renamed)
    examples = {}
    moves = {}
    references.each do |reference|
      path, line = reference.split(":")
      current = (@specs[path] ||= read_spec(path))[line.to_i]
      expected = recorded[reference] unless @accept.include?(reference)
      raise ArgumentError, "#{reference} must cite an it or describe" unless expected || current

      examples[reference] = expected || current
      next if examples[reference] == current

      lines = @specs[path].select { |_, example| example == expected }.keys
      problem = mismatch(name, reference, expected, current, lines)
      raise ArgumentError, problem unless @move_links

      lines.one? ? moves[reference] = "#{path}:#{lines.first}" : @unmoved << "#{MAP}:#{number}: #{problem}"
    end
    moved = examples.transform_keys { |reference| moves.fetch(reference, reference) }
    if moved.size < examples.size
      @unmoved << "#{MAP}:#{number}: \"#{name}\" keeps its links: moving them would cite one line for two examples"
      return examples
    end
    @moves[number] = moves unless moves.empty?
    moved
  end

  def mismatch(name, reference, expected, current, lines)
    found = current ? "\"#{current}\"" : "no it or describe"
    today = case lines.size
            when 0 then "absent from that file"
            when 1 then "now on line #{lines.first}: run ruby scripts/rfc_map.rb --move-links"
            else "ambiguous, on lines #{lines.join(", ")}"
            end
    "\"#{name}\" cites #{reference}, recorded as \"#{expected}\". " \
      "That line now has #{found}. The recorded example is #{today}"
  end

  def with_moved_links(text)
    text.each_line.with_index(1).map do |line, number|
      next line unless (moves = @moves[number])

      line.gsub(LINK) do |link|
        path, old = Regexp.last_match.captures
        new = moves["#{path}:#{old}"]&.split(":")&.last
        new ? "[#{path}:#{new}](../#{path}#L#{new}" : link
      end
    end.join
  end

  def refuse_repeats(references)
    repeated = references.find { |reference| references.count(reference) > 1 }
    raise ArgumentError, "#{repeated} appears #{references.count(repeated)} times" if repeated
  end

  def boundaries(text)
    require_section(text, BOUNDARY_START, BOUNDARY_FINISH, "RFC 9112 boundaries")
    lines = text.lines(chomp: true)
    first = lines.index(BOUNDARY_START)
    finish = lines.index(BOUNDARY_FINISH)
    unless first && finish && lines[first + 1, 2] == [BOUNDARY_HEADER, BOUNDARY_DIVIDER]
      raise ArgumentError, "expected the RFC 9112 boundaries table between its markers"
    end

    rows = (first + 3...finish).map do |index|
      boundary(lines[index], index + 1)
    rescue ArgumentError, SystemCallError => error
      raise ArgumentError, "#{MAP}:#{index + 1}: #{error.message}"
    end
    REQUIRED_BOUNDARIES.each do |subject, input|
      next if rows.any? { |row| row[:input] == input }

      raise ArgumentError, "#{MAP}: the RFC 9112 boundaries need the row \"#{input}\" for #{subject} coverage"
    end
    rows
  end

  # One example can prove several edges, so only a cell may not repeat a reference.
  def boundary(line, number)
    cells = line.delete_prefix("| ").delete_suffix(" |").split(" | ", -1)
    unless line.start_with?("| ") && line.end_with?(" |") && cells.size == 6 && cells.none? { |cell| cell.strip.empty? }
      raise ArgumentError, "malformed boundary row"
    end

    references = cells.flat_map do |cell|
      stray = cell.gsub(BOUNDARY_LINK, "")[%r{\]\(\.\./spec/[^)]*\)?|#{REFERENCE}}]
      raise ArgumentError, "expected a spec link: #{stray}" if stray

      cell.scan(BOUNDARY_LINK).map { |citation| citation.join(":") }.tap { |list| refuse_repeats(list) }
    end
    raise ArgumentError, "boundary row cites no example" if references.empty?

    { input: cells.first, evidence: evidence(cells.first, references.uniq, number) }
  end

  def feature_references(cell)
    cell.split("<br>", -1).map do |link|
      match = CITE.match(link)
      raise ArgumentError, "expected a spec link: #{link}" unless match

      match.captures.join(":")
    end.tap { |list| refuse_repeats(list) }
  end

  def feature(line, heading, number)
    cells = line.delete_prefix("| ").delete_suffix(" |").split(" | ", -1)
    unless heading && line.start_with?("| ") && line.end_with?(" |") && cells.length == 7 && line.scan(/(?<!\\)\|/).size == 8
      raise ArgumentError, "malformed feature row"
    end
    name, section, source, links, limits, status, gap = cells
    if !STATES.include?(status) || cells.any? { |cell| cell.strip.empty? }
      raise ArgumentError, "missing feature data or invalid boundary status"
    end
    if %w[partial no].include?(status)
      # Spec and gap cells have their own anchored grammars. Accept only
      # canonical issue links in the remaining cells, including secondary ones.
      prose = [name, section, source, limits].join(" ").gsub(ISSUE_LINK) do
        require_open_issue(Regexp.last_match(1))
        ""
      end
      if prose.match?(%r{\[|\#\d|/issues/|https?://|<a\b}i)
        raise ArgumentError, "use canonical Amber issue links in gap rows"
      end
    end

    citations = evidence(name, feature_references(links), number)
    { rfc: heading.split(": ", 2).first, section: section, feature: name, status: status,
      spec: citations.keys.first, issue: gap_reference(status, gap), evidence: citations,
      source: source, limits: limits, group: heading }
  end

  # Counts and the supplemental HTTP/1 table have six columns. Recognize
  # seven-column candidates even if the leading pipe or table is missing.
  def feature_row?(line)
    line.strip.delete_prefix("|").delete_suffix("|").scan(/(?<!\\)\|/).size >= 6
  end

  def features(text)
    rows = []
    heading = nil
    state = :counts
    text.each_line(chomp: true).with_index(1) do |line, number|
      if state == :counts
        raise ArgumentError, "feature before end of counts" if feature_row?(line)
        state = :outside if line == FINISH
      elsif state == :divider
        raise ArgumentError, "expected feature divider" unless line == DIVIDER
        state = :first
      elsif state == :outside && line == HEADER
        raise ArgumentError, "missing standard heading" unless heading
        state = :divider
      elsif state == :first || state == :rows
        if line.strip.empty?
          raise ArgumentError, "empty feature table" if state == :first
          state = :outside
          heading = nil
        else
          rows << feature(line, heading, number)
          state = :rows
        end
      elsif feature_row?(line) && line != DIVIDER
        raise ArgumentError, "feature outside its table"
      elsif line.match?(/\A##(?:\s|$)/)
        heading = line.delete_prefix("##").strip
        heading = nil if heading.empty?
      end
    rescue ArgumentError, SystemCallError => error
      raise ArgumentError, "#{MAP}:#{number}: #{error.message}"
    end
    raise ArgumentError, "#{MAP}:#{text.lines.size}: incomplete feature table" if [:divider, :first].include?(state)
    rows
  end

  def summary(rows)
    tested = rows.count { |row| row[:status] != "n/a" }
    raise ArgumentError, "no testable feature rows" if tested.zero?

    yes = rows.count { |row| row[:status] == "yes" }
    percentage = format("%.1f%%", 100.0 * yes / tested)
    result = [START, "", "**#{rows.size} features** · #{yes} of #{tested} applicable rows " \
              "labeled `yes` (#{percentage}). Excludes `n/a`.", "",
              "| Standard | Rows | yes | partial | no | n/a |", "|---|---:|---:|---:|---:|---:|"]
    groups = rows.group_by { |row| row[:group] }
    groups.to_a.push(["Total", rows]).each do |group, members|
      counts = STATES.map { |state| members.count { |row| row[:status] == state } }
      result << "| #{group} | #{members.size} | #{counts.join(" | ")} |"
    end
    result.push("", FINISH).join("\n")
  end
end

if $PROGRAM_NAME == __FILE__
  mode, *references = ARGV
  options = { nil => {}, "--check" => { check: true }, "--move-links" => { move_links: true } }[mode] if references.empty?
  if mode == "--accept" && references.any? && references.all?(/\A#{RfcMap::REFERENCE}\z/)
    options = { accept: references }
  end
  abort "Usage: ruby scripts/rfc_map.rb [--check | --move-links | --accept SPEC:LINE...]" unless options
  begin
    RfcMap.new.run(**options)
  rescue ArgumentError, SystemCallError => error
    abort error.message
  end
end
