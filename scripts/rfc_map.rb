# frozen_string_literal: true

# Run ruby scripts/rfc_map.rb from the repository root to refresh both outputs.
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
  CITE = %r{\A\[(spec/[\w./-]+_spec\.cr):([1-9]\d*)\]\(\.\./\1#L\2\)\z}
  ISSUE_LINK = %r{\[#([1-9]\d*)\]\(https://github\.com/amberframework/amber/issues/\1\)}
  ISSUE = /\A#{ISSUE_LINK}\z/
  RECORD = %r{\A\[[^\]]+\]\((decisions/\d{4}-[a-z0-9-]+\.md)\)\z}

  def initialize(&issue_lookup)
    @issue_lookup = issue_lookup || method(:open_issue?)
  end

  def run(check: false)
    markdown, json = render(File.read(MAP))
    { MAP => markdown, JSON_MAP => json }.each do |path, content|
      if check
        next if File.file?(path) && File.read(path) == content

        raise ArgumentError, "#{path} is stale. Run ruby scripts/rfc_map.rb"
      end
      File.write(path, content)
    end
  end

  def render(text)
    prefix, _, rest = text.partition(START)
    _, finish, body = rest.partition(FINISH)
    if finish.empty? || text.scan(START).size != 1 || text.scan(FINISH).size != 1
      raise ArgumentError, "expected one counts section"
    end

    # Each render checks the current files and issue states once per unique target.
    @specs = {}
    @issues = {}
    rows = features(text)
    [prefix + summary(rows) + body, JSON.pretty_generate(rows) + "\n"]
  end

  private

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

    File.readlines(resolved, chomp: true)
  rescue Errno::ENOENT, Errno::ENOTDIR
    raise ArgumentError, "missing spec file: #{path}"
  end

  def evidence(cell)
    cell.split("<br>", -1).each_with_object({}) do |link, citations|
      match = CITE.match(link)
      raise ArgumentError, "expected a spec link: #{link}" unless match

      path, number = match.captures
      lines = @specs[path] ||= read_spec(path)
      index = number.to_i - 1
      unless index < lines.size && lines[index].match?(/\A\s*(?:it|describe)\s+\S/)
        raise ArgumentError, "#{path}:#{number} must cite an it or describe"
      end
      citations["#{path}:#{number}"] = lines[index].strip
    end
  end

  def feature(line, heading)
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

    citations = evidence(links)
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
          rows << feature(line, heading)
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
  abort "Usage: ruby scripts/rfc_map.rb [--check]" unless [[], ["--check"]].include?(ARGV)
  begin
    RfcMap.new.run(check: ARGV == ["--check"])
  rescue ArgumentError, SystemCallError => error
    abort error.message
  end
end
