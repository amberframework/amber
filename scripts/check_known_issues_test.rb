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
  OPEN = [OpenIssueTable::Issue.new("crimson-knight/grant#1", "Title", [])].freeze
  STATES = ["open", "closed", nil].freeze
  A = "crimson-knight/grant#1"
  B = "amberframework/amber#2"

  # The rule in the words of the release: what one issue may look like.
  def allowed?(listed, row, state)
    return false if state.nil?
    state == "open" ? row || !listed : !row
  end

  # Every pair of issues in every situation: listed or not, row or not, each answer.
  def test_every_pair_of_issues
    situations = [true, false].product([true, false], STATES).select { |listed, row, _| listed || row }
    pairs = situations.product(situations)
    pairs.each do |first, second|
      both = {A => first, B => second}
      listed = both.select { |_, (is_listed, _, _)| is_listed }.keys
      rows = both.select { |_, (_, has_row, _)| has_row }.keys
      states = both.map { |issue, (_, _, state)| [issue, state] }.to_h
      named = Subject.check(listed, rows, states).map { |fault| fault[/\A[^:]+/] }.uniq
      expected = both.reject { |_, situation| allowed?(*situation) }.keys
      assert_equal expected.sort, named.sort, both.inspect
    end
    assert_equal 81, pairs.size
  end

  def test_the_words_of_each_fault
    silent = "#{A}: GitHub gave no answer, so it counts as open"
    missing = "#{A}: open and without a row in #{Subject::PAGE}"
    assert_equal ["#{A}: closed, so its row leaves #{Subject::PAGE}"], Subject.faults(A, true, "closed")
    assert_equal [missing], Subject.faults(A, false, "open")
    assert_equal [silent, missing], Subject.faults(A, false, nil)
    assert_equal [silent], Subject.faults(A, true, "locked")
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

  # Runs the whole check on this release's own files with chosen answers.
  def run_check(page: PAGE, states: Hash.new("open"), table: OPEN)
    page = OpenIssueTable.write(page, OPEN, [])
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

  def test_this_release_passes_with_every_issue_open
    assert_equal [0, [summary(PAGE, 0)]], run_check
  end

  def test_each_row_taken_out_is_named
    LISTED.each do |issue|
      repository, number = issue.split("#")
      page = PAGE.lines.reject { |line| line =~ OpenIssueTable::ROW && [$1, $2] == [repository, number] }.join
      assert_equal [1, ["#{issue}: open and without a row in #{Subject::PAGE}", summary(page, 1)]], run_check(page: page)
    end
  end

  def test_each_closed_issue_left_in_is_named
    OpenIssueTable.written(PAGE).each do |issue|
      states = Hash.new("open").merge(issue => "closed")
      assert_equal [1, ["#{issue}: closed, so its row leaves #{Subject::PAGE}", summary(PAGE, 1)]], run_check(states: states)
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

  def test_a_missing_file_fails
    Dir.mktmpdir do |root|
      output = StringIO.new
      assert_equal 1, Subject.run(root, "", output)
      assert_match(/\ANo such file or directory .*open-issues\.txt\n\z/, output.string)
    end
  end

  # Answers a request the way Net::HTTP does, or raises.
  def ask(answers, sign_in = true)
    key = "placeholder" if sign_in
    asked = 0
    start = lambda do |host, port, options, &block|
      assert_equal ["api.github.com", 443, 10, 10],
                   [host, port, options[:open_timeout], options[:read_timeout]]
      answer = answers.fetch(asked)
      asked += 1
      raise answer if answer.is_a?(Exception)
      http = Object.new
      http.define_singleton_method(:request) do |request|
        raise "wrong path #{request.path}" unless request.path == "/repos/crimson-knight/grant/issues/1"
        raise "wrong token" unless request["Authorization"] == (key && "Bearer #{key}")
        answer
      end
      block.call(http)
    end
    [Net::HTTP.stub(:start, start) { Subject.state(A, key) }, asked]
  end

  def response(type, body)
    type.new("1.1", "", "").tap { |answer| answer.define_singleton_method(:body) { body } }
  end

  def test_github_is_asked_twice_before_it_counts_as_silent
    open = response(Net::HTTPOK, '{"state":"open"}')
    closed = response(Net::HTTPOK, '{"state":"closed"}')
    missing = response(Net::HTTPNotFound, '{"message":"Not Found"}')
    broken = response(Net::HTTPOK, "<html>")
    assert_equal ["open", 1], ask([open])
    assert_equal ["open", 1], ask([open], false)
    assert_equal ["closed", 2], ask([Errno::ECONNREFUSED.new, closed])
    assert_equal ["open", 2], ask([broken, open])
    assert_equal [nil, 2], ask([missing, missing])
    assert_equal [nil, 2], ask([Net::ReadTimeout.new, SocketError.new])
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
