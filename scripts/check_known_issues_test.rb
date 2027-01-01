# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "stringio"
require "tmpdir"
require "yaml"
require_relative "check_known_issues"

class CheckKnownIssuesTest < Minitest::Test
  Subject = KnownIssues
  ROOT = File.expand_path("..", __dir__)
  LISTED = Subject.list(File.read("#{ROOT}/#{Subject::LIST}"))
  PAGE = File.read("#{ROOT}/#{Subject::PAGE}", encoding: "UTF-8")
  REPAIRED = Subject.repaired(PAGE)
  OPEN = [OpenIssueTable::Issue.new("crimson-knight/grant#1", "Title", [])].freeze
  STATES = ["open", "closed", nil].freeze
  A = "crimson-knight/grant#1"
  B = "amberframework/amber#2"

  # The rule in the words of the release: what one issue may look like.
  def allowed?(listed, row, state)
    return false if state.nil?
    state == "open" ? row == :open || (row.nil? && !listed) : row != :open
  end

  # Every pair of issues in every situation: listed or not, each place of its row, each answer.
  def test_every_pair_of_issues
    situations = [true, false].product([nil, :open, :repaired], STATES).select { |listed, row, _| listed || row }
    pairs = situations.product(situations)
    pairs.each do |first, second|
      both = {A => first, B => second}
      listed = both.select { |_, (is_listed, _, _)| is_listed }.keys
      rows = both.select { |_, (_, has_row, _)| has_row }.keys
      repaired = both.select { |_, (_, row, _)| row == :repaired }.keys
      states = both.map { |issue, (_, _, state)| [issue, state] }.to_h
      named = Subject.check(listed, rows, repaired, states).map { |fault| fault[/\A[^:]+/] }.uniq
      expected = both.reject { |_, situation| allowed?(*situation) }.keys
      assert_equal expected.sort, named.sort, both.inspect
    end
    assert_equal 225, pairs.size
  end

  def test_the_words_of_each_fault
    silent = "#{A}: GitHub gave no answer, so it counts as open"
    missing = "#{A}: open and without a row in #{Subject::PAGE}"
    leaves = "#{A}: closed, so its row leaves #{Subject::PAGE} or moves to the repaired part"
    assert_equal [leaves], Subject.faults(A, :open, "closed")
    assert_equal ["#{A}: open, so its row leaves the repaired part of #{Subject::PAGE}"], Subject.faults(A, :repaired, "open")
    assert_equal [missing], Subject.faults(A, nil, "open")
    assert_equal [silent, missing], Subject.faults(A, nil, nil)
    assert_equal [silent], Subject.faults(A, :open, "locked")
    assert_equal [silent], Subject.faults(A, :repaired, nil)
  end

  def test_rows_start_with_their_link
    link = "[Grant #1](https://github.com/crimson-knight/grant/issues/1)"
    assert_equal [A], OpenIssueTable.ids("- #{link} — Text\n")
    assert_equal [A], OpenIssueTable.ids("| #{link} | Text |\n")
    assert_empty OpenIssueTable.ids("Text about #{link}\n  See #{link}.\n")
    assert_empty OpenIssueTable.ids("- [Grant](https://github.com/crimson-knight/grant/issues)\n")
  end

  def test_the_list_refuses_what_it_cannot_read
    assert_equal [A, B], Subject.list("#{A}\n#{B}\n")
    {"" => "names no issue",
     "#{A}\n\n#{B}\n" => 'holds "", expected OWNER/REPO#N',
     "crimson-knight/grant#0\n" => 'holds "crimson-knight/grant#0", expected OWNER/REPO#N',
     "grant#1\n" => 'holds "grant#1", expected OWNER/REPO#N',
     "#{A}\n#{A}\n" => "names #{A} twice"}.each do |text, message|
      error = assert_raises(Subject::Invalid) { Subject.list(text) }
      assert_equal "#{Subject::LIST} #{message}", error.message
    end
  end

  def test_the_repaired_part_holds_the_rows_between_its_marks
    first, last = Subject::REPAIRED_FIRST, Subject::REPAIRED_LAST
    row, other = [1, 2].map { |number| "- [Grant ##{number}](https://github.com/crimson-knight/grant/issues/#{number}) — Text\n" }
    assert_equal [A], Subject.repaired("#{first}#{row}#{last}#{other}")
    assert_empty Subject.repaired("#{row}#{first}#{last}#{other}")
    marks = "needs one #{first.strip} before one #{last.strip}"
    {"" => marks, first => marks, last + first => marks, first + first + last => marks, first + last + last => marks,
     "#{row}#{first}#{row}#{last}" => "has #{A} in its repaired part and outside it"}.each do |page, message|
      error = assert_raises(Subject::Invalid) { Subject.repaired(page) }
      assert_equal "#{Subject::PAGE} #{message}", error.message
    end
  end

  # What GitHub says about this release's issues when the page is right.
  def right_states
    Hash.new("open").merge(REPAIRED.map { |issue| [issue, "closed"] }.to_h)
  end

  # Runs the whole check on this release's own files with chosen answers.
  def run_check(page: PAGE, states: right_states, table: OPEN, excluded: [])
    page = OpenIssueTable.write(page, OPEN, excluded)
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, File.dirname(Subject::PAGE)))
      File.write(File.join(root, Subject::LIST), LISTED.join("\n") + "\n")
      File.write(File.join(root, Subject::PAGE), page)
      output = StringIO.new
      code = OpenIssueTable.stub(:open_issues, table) do
        Subject.stub(:state, ->(issue, _) { states[issue] }) { Subject.run(root, "", output) }
      end
      [code, output.string.lines.map(&:chomp)]
    end
  end

  def summary(page, faults)
    "Known issues: #{LISTED.size} listed, #{OpenIssueTable.written(page).size} rows, #{faults} faults"
  end

  def test_this_release_passes_with_only_the_repaired_issues_closed
    assert_equal [0, [summary(PAGE, 0)]], run_check
  end

  def test_each_row_taken_out_is_named
    LISTED.each do |issue|
      repository, number = issue.split("#")
      page = PAGE.lines.reject { |line| line =~ OpenIssueTable::ROW && [$1, $2] == [repository, number] }.join
      assert_equal [1, ["#{issue}: open and without a row in #{Subject::PAGE}", summary(page, 1)]], run_check(page: page)
    end
  end

  def test_each_issue_with_the_other_state_is_named
    OpenIssueTable.written(PAGE).each do |issue|
      state, words = if REPAIRED.include?(issue)
                       ["open", "open, so its row leaves the repaired part of #{Subject::PAGE}"]
                     else
                       ["closed", "closed, so its row leaves #{Subject::PAGE} or moves to the repaired part"]
                     end
      assert_equal [1, ["#{issue}: #{words}", summary(PAGE, 1)]], run_check(states: right_states.merge(issue => state))
    end
  end

  def test_silence_names_every_issue
    issues = LISTED | OpenIssueTable.written(PAGE)
    expected = issues.map { |issue| "#{issue}: GitHub gave no answer, so it counts as open" }
    assert_equal [1, expected + [summary(PAGE, issues.size)]], run_check(states: {})
  end

  def test_a_table_that_differs_from_github_fails
    assert_equal [1, ["#{A}: closed or outside milestone 2.0.0, so its line leaves the table", summary(PAGE, 1)]], run_check(table: [])
  end

  def test_a_different_omitted_issue_fails_the_release_check
    assert_equal [0, [summary(PAGE, 0)]], run_check(excluded: [A])
    replacement = OpenIssueTable::Issue.new(B, "Title", [])
    assert_equal [1, ["The set of open issues left out does not match the page", summary(PAGE, 1)]],
                 run_check(excluded: [A], table: [replacement])
  end

  def test_a_missing_file_fails
    Dir.mktmpdir do |root|
      output = StringIO.new
      assert_equal 1, Subject.run(root, "", output)
      assert_match(/\ANo such file or directory .*open-issues\.txt\n\z/, output.string)
    end
  end

  def test_the_state_is_what_github_says
    {{"state" => "open"} => "open", {"state" => "closed"} => "closed", nil => nil}.each do |answer, state|
      asked = lambda do |path, _|
        assert_equal "/repos/crimson-knight/grant/issues/1", path
        answer
      end
      assert_equal [state], [OpenIssueTable.stub(:answer, asked) { Subject.state(A, "") }]
    end
  end

  def test_the_workflow_runs_the_check_for_release_branches_and_tags
    workflow = YAML.safe_load(File.read("#{ROOT}/.github/workflows/known-issues.yml"))
    assert_equal({"push" => {"branches" => ["release/**"], "tags" => ["v2.*"]}, "workflow_dispatch" => nil}, workflow["on"])
    job = workflow.fetch("jobs").fetch("known-issues")
    refute job.key?("if")
    step = job.fetch("steps").last
    assert_equal({"name" => "Compare the page, the list and GitHub", "env" => {"GH_TOKEN" => "${{ github.token }}"},
                  "run" => "ruby scripts/check_known_issues.rb"}, step)
  end
end
