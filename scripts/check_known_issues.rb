# frozen_string_literal: true

require_relative "open_issue_table"

# Compares the known-issues page with the release's issue list and with GitHub.
# ruby scripts/check_known_issues.rb
class KnownIssues
  LIST = "docs/release-candidate-1/open-issues.txt"
  PAGE = OpenIssueTable::PAGE
  REPAIRED_FIRST = "<!-- repaired:start -->\n"
  REPAIRED_LAST = "<!-- repaired:end -->\n"
  WORKERS = 8 # About 50 issues, so a silent GitHub ends within three minutes.
  class Invalid < StandardError; end

  def self.list(text)
    issues = text.split("\n")
    raise Invalid, "#{LIST} names no issue" if issues.empty?
    issues.each { |issue| raise Invalid, "#{LIST} holds #{issue.inspect}, expected OWNER/REPO#N" unless OpenIssueTable::ISSUE.match?(issue) }
    twice = issues.find { |issue| issues.count(issue) > 1 }
    raise Invalid, "#{LIST} names #{twice} twice" if twice
    issues
  end

  # Returns the issues with a row in the repaired part: closed on GitHub, and still a fault of the version that
  # this release pins.
  def self.repaired(page)
    raise Invalid, "#{PAGE} needs one #{REPAIRED_FIRST.strip} before one #{REPAIRED_LAST.strip}" unless
      page.scan(REPAIRED_FIRST).size == 1 && page.scan(REPAIRED_LAST).size == 1 && page.index(REPAIRED_FIRST) < page.index(REPAIRED_LAST)
    before, rest = page.split(REPAIRED_FIRST, 2)
    part, after = rest.split(REPAIRED_LAST, 2)
    repaired = OpenIssueTable.ids(part)
    twice = (repaired & OpenIssueTable.ids(before + after)).first
    raise Invalid, "#{PAGE} has #{twice} in its repaired part and outside it" if twice
    repaired
  end

  # The whole rule for one issue that is on the list or has a row. The row is nil, :open or :repaired. Any state but
  # "open" and "closed" is silence, and an issue GitHub is silent about counts as open.
  def self.faults(issue, row, state)
    faults = []
    faults << "#{issue}: GitHub gave no answer, so it counts as open" unless %w[open closed].include?(state)
    faults << "#{issue}: closed, so its row leaves #{PAGE} or moves to the repaired part" if row == :open && state == "closed"
    faults << "#{issue}: open, so its row leaves the repaired part of #{PAGE}" if row == :repaired && state == "open"
    faults << "#{issue}: open and without a row in #{PAGE}" if !row && state != "closed"
    faults
  end

  def self.check(listed, rows, repaired, states)
    (listed | rows).flat_map do |issue|
      row = (repaired.include?(issue) ? :repaired : :open) if rows.include?(issue)
      faults(issue, row, states[issue])
    end
  end

  # Returns "open", "closed" or nil.
  def self.state(issue, token)
    repository, number = issue.split("#")
    answer = OpenIssueTable.answer("/repos/#{repository}/issues/#{number}", token)
    answer && answer["state"]
  end

  def self.states(issues, token)
    waiting = Queue.new
    issues.each { |issue| waiting << issue }
    WORKERS.times { waiting << nil }
    answers = Queue.new
    Array.new(WORKERS) do
      Thread.new do
        while (issue = waiting.pop)
          answers << [issue, state(issue, token)]
        end
      end
    end.each(&:join)
    Array.new(answers.size) { answers.pop }.to_h
  end

  def self.run(root, token, output)
    listed = list(File.read(File.join(root, LIST)))
    page = File.read(File.join(root, PAGE), encoding: "UTF-8")
    rows = OpenIssueTable.written(page)
    faults = check(listed, rows, repaired(page), states(listed | rows, token))
    faults.concat(OpenIssueTable.faults(page, OpenIssueTable.open_issues(token)))
    output.puts faults
    output.puts "Known issues: #{listed.size} listed, #{rows.size} rows, #{faults.size} faults"
    faults.empty? ? 0 : 1
  rescue Invalid, OpenIssueTable::Invalid, SystemCallError => error
    output.puts error.message
    1
  end
end

exit KnownIssues.run(File.expand_path("..", __dir__), ENV["GH_TOKEN"], $stdout) if $PROGRAM_NAME == __FILE__
