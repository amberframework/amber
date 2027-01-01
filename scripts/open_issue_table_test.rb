# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "stringio"
require "tmpdir"
require_relative "open_issue_table"

class OpenIssueTableTest < Minitest::Test
  Subject = OpenIssueTable
  A = "crimson-knight/grant#1"
  B = "crimson-knight/grant#10"
  GAP = "\n#{"Open issues of milestone 2.0.0 without a line on this page: "}"

  def issue(id, title = "Title", labels = [])
    Subject::Issue.new(id, title, labels)
  end

  def row(id)
    "- [Grant](https://github.com/#{id.sub("#", "/issues/")}) — Written\n"
  end

  def page(rows, table, number)
    rows.map { |id| row(id) }.join + "\n" + Subject::FIRST + table + Subject::LAST + GAP + "#{number}\n"
  end

  # What GitHub says of an issue, whether it has a written row, and whether it is excluded.
  ANSWERS = [nil, "Title", "New title"].freeze
  SITUATIONS = ANSWERS.product([true, false], [true, false]).freeze

  # An open issue stands on the page once, and an excluded one is counted without naming it.
  def test_every_pair_of_issues_is_written_as_the_rule_says
    SITUATIONS.product(SITUATIONS).each do |pair|
      both = [A, B].zip(pair)
      open = both.map { |id, (title, _, _)| issue(id, title) if title }.compact
      rows = both.select { |_, (_, written, _)| written }.map(&:first)
      excluded = both.select { |_, (_, _, is_excluded)| is_excluded }.map(&:first)
      after = Subject.write(page(rows, "", 7), open, excluded)
      hidden = both.select { |_, (title, written, is_excluded)| title && !written && is_excluded }.map(&:first)
      shown = both.select { |_, (title, written, is_excluded)| title && !written && !is_excluded }.map(&:first)
      assert_equal shown, Subject.ids(Subject.parts(after)[1]), pair.inspect
      assert_equal hidden.size.to_s, after[Subject::LEFT_OUT, 1], pair.inspect
      assert_empty Subject.faults(after, open), pair.inspect
      assert_equal after, Subject.write(after, open, excluded), pair.inspect
    end
  end

  # Every change on GitHub after the table was written.
  def test_every_later_change_is_named
    changes = SITUATIONS.product(ANSWERS)
    changes.each do |(title, written, is_excluded), later|
      rows = written ? [A] : []
      before = Subject.write(page(rows, "", 0), title ? [issue(A, title)] : [], is_excluded ? [A] : [])
      has_line = title && !written && !is_excluded
      counted = title && !written && is_excluded ? 1 : 0
      missing = later && !written && !has_line ? 1 : 0
      expected = []
      expected << "#{A}: closed or outside milestone 2.0.0, so its line leaves the table" if has_line && !later
      expected << "#{A}: its title or labels changed, so its line changes" if has_line && later && later != title
      expected << "#{missing} open issues are not in the table; the page says #{counted}" if missing != counted
      assert_equal expected, Subject.faults(before, later ? [issue(A, later)] : []), [title, written, is_excluded, later].inspect
    end
    assert_equal 36, changes.size
  end

  def test_a_line_beside_a_written_row_is_named
    table = Subject.render([issue(A)])
    assert_equal ["#{A}: has a written row, so its line leaves the table"], Subject.faults(page([A], table, 0), [issue(A)])
  end

  def test_the_lines_stand_in_order_once_and_alone
    open = [issue(B), issue("crimson-knight/grant#9"), issue("amberframework/amber#30")]
    table = Subject.render(open)
    assert_equal ["amberframework/amber#30", "crimson-knight/grant#9", B], Subject.ids(table)
    lines = table.lines
    [lines[0..1] + lines[2..-1].reverse, lines + [lines.last], lines + ["Text\n"]].each do |changed|
      assert_equal ["The table is not the one that scripts/open_issue_table.rb writes"],
                   Subject.faults(page([], changed.join, 0), open)
    end
  end

  def test_the_line_of_an_issue
    line = "| [#{A}](https://github.com/crimson-knight/grant/issues/1) | SQLite: a fault | SQLite |\n"
    assert_equal line, issue(A, "SQLite: a fault").line
  end

  def test_the_database_comes_from_the_title_or_a_label
    {["A fault", []] => "all", ["PostgreSQL: a fault", []] => "PostgreSQL", ["A fault", ["db:mysql"]] => "MySQL",
     ["mysql and postgres", ["SQLite"]] => "SQLite, PostgreSQL, MySQL", ["SQL text", ["bug"]] => "all"}.each do |(title, labels), name|
      assert_equal name, issue(A, title, labels).database
    end
  end

  def test_a_title_is_plain_text
    {"a | b" => "a &#124; b", "`x`" => "&#96;x&#96;", "<b> &lt;" => "&#60;b&#62; &#38;lt;", "ask @name" => "ask @&#8203;name",
     "[x](y)" => "&#91;x&#93;(y)", "*a* _b_ ~c~ $d$ \\" => "&#42;a&#42; &#95;b&#95; &#126;c&#126; &#36;d&#36; &#92;",
     "a\nb\tc" => "a b c", "Grant’s #5" => "Grant’s #5"}.each { |title, text| assert_equal text, Subject.plain(title) }
    hostile = issue(A, "x |\n| [#{B}](https://github.com/crimson-knight/grant/issues/10) #{Subject::LAST}")
    assert_equal [A], Subject.ids(hostile.line)
    assert_equal 1, hostile.line.lines.size
    assert_equal 4, hostile.line.count("|")
  end

  def test_a_page_without_its_places_is_refused
    places = "#{Subject::PAGE} needs one <!-- open-issues:start --> before one <!-- open-issues:end -->"
    good = page([], "", 0)
    {good.sub(Subject::FIRST, "") => places, good.sub(Subject::LAST, "") => places, good + Subject::LAST => places,
     Subject::FIRST + good => places, Subject::LAST + Subject::FIRST + GAP + "0\n" => places,
     good.sub(/\d+$/, "") => "#{Subject::PAGE} needs one line with the number of issues left out",
     good + GAP + "0\n" => "#{Subject::PAGE} needs one line with the number of issues left out"}.each do |text, message|
      assert_equal message, assert_raises(Subject::Invalid) { Subject.parts(text) }.message
    end
  end

  # Answers each path from a table of pages and records what was asked.
  def read_from(answers)
    asked = []
    result = Subject.stub(:answer, ->(path, _) { asked << path; answers.call(path) }) { Subject.open_issues("") }
    [result, asked]
  end

  def github(issues)
    lambda do |path|
      next [{"title" => "2.0.0-rc", "number" => 3}, {"title" => "2.0.0", "number" => 4}] if path.include?("/milestones?")
      raise "wrong milestone in #{path}" unless path.include?("state=open") && path.include?("milestone=4&")
      path.include?("/amber/") ? issues.each_slice(100).to_a.fetch(path[/&page=(\d+)/, 1].to_i - 1, []) : []
    end
  end

  def entry(number, more = {})
    {"number" => number, "title" => "T#{number}", "labels" => [{"name" => "bug"}]}.merge(more)
  end

  def test_every_page_of_issues_is_read
    [0, 1, 99, 100, 101, 200].each do |count|
      result, asked = read_from(github((1..count).map { |number| entry(number) }))
      assert_equal (1..count).map { |number| "amberframework/amber##{number}" }, result.map(&:id)
      assert_equal count / 100 + 1, asked.grep(%r{/amber/issues}).size
    end
    assert_equal issue("amberframework/amber#5", "T5", ["bug"]), read_from(github([entry(5)])).first.first
    assert_empty read_from(github([entry(5, "pull_request" => {})])).first
  end

  def test_silence_and_a_missing_milestone_end_the_read
    full = github((1..100).map { |number| entry(number) })
    silent = ->(path) { path.include?("&page=2") ? nil : full.call(path) }
    error = assert_raises(Subject::Invalid) { read_from(silent) }
    assert_equal "GitHub gave no answer for /repos/amberframework/amber/issues", error.message
    error = assert_raises(Subject::Invalid) { read_from(->(_) { [] }) }
    assert_equal "amberframework/amber has no milestone 2.0.0", error.message
  end

  # Runs the command in a repository of its own.
  def run_command(excluded: nil, inside: false, open: [issue(A), issue(B)])
    Dir.mktmpdir do |folder|
      root = File.join(folder, "repository")
      target = File.join(root, Subject::PAGE)
      FileUtils.mkdir_p(File.dirname(target))
      File.write(target, page([], "", 0))
      file = File.join(inside ? root : folder, "excluded.txt")
      File.write(file, excluded) if excluded
      output = StringIO.new
      code = Subject.stub(:open_issues, ->(_) { open || raise(Subject::Invalid, "silent") }) do
        Subject.run(root, excluded && file, "", output)
      end
      [code, output.string, File.read(target)]
    end
  end

  def test_the_command_writes_the_page
    code, words, text = run_command
    assert_equal [0, "2 lines written; 0 open issues are not in the table\n"], [code, words]
    assert_equal page([], Subject.render([issue(A), issue(B)]), 0), text
  end

  def test_an_excluded_issue_is_counted_and_never_named
    code, words, text = run_command(excluded: "#{A}\ncrimson-knight/grant#77\n")
    assert_equal [0, "1 lines written; 1 open issues are not in the table\n"], [code, words]
    checksum = "78183765df0fbf247c8e301a244c52851cb40258daf578462261096768bc3f8e"
    assert_equal page([], Subject.render([issue(B)]), "1 <!-- sha256:#{checksum} -->"), text
    changed = Subject.faults(text, [issue(A), issue(B), issue("crimson-knight/grant#2")])
    assert_equal ["2 open issues are not in the table; the page says 1"], changed
  end

  # Every ordered subset, including a swap across repositories with the same issue number.
  def test_only_the_same_omitted_issues_pass
    ids = [A, B, "amberframework/amber#1", "amberframework/amber_cli#1"]
    sets = (0..ids.size).flat_map { |size| ids.permutation(size).to_a }
    assert_equal 65, sets.size
    sets.product(sets) do |before, later|
      original = before.map { |id| issue(id) }
      changed = later.map { |id| issue(id, "New title") }
      saved = Subject.write(page([], "", 0), original, ids)
      expected = if before.size != later.size
                   ["#{later.size} open issues are not in the table; the page says #{before.size}"]
                 elsif (before - later).any?
                   ["The set of open issues left out does not match the page"]
                 else
                   []
                 end
      assert_empty Subject.faults(saved, original)
      assert_equal expected, Subject.faults(saved, changed), [before, later].inspect
      renewed = Subject.write(saved, changed, ids)
      assert_equal Subject.write(page([], "", 0), changed, ids), renewed
      assert_empty Subject.faults(renewed, changed)
      assert_equal saved, Subject.write(renewed, original, ids)
    end
  end

  def test_a_count_alone_or_the_wrong_checksum_cannot_cover_an_omission
    [1, "1 <!-- sha256:#{'0' * 64} -->"].each do |footer|
      text = page([], Subject::HEAD, footer)
      assert_equal ["The set of open issues left out does not match the page"], Subject.faults(text, [issue(A)])
      assert_empty Subject.faults(Subject.write(text, [issue(A)], [A]), [issue(A)])
    end
  end

  def test_the_checksum_has_exactly_64_lowercase_hex_digits
    ["", "a" * 63, "a" * 65, "g" * 64, "A" * 64].each do |checksum|
      text = page([], Subject::HEAD, "1 <!-- sha256:#{checksum} -->")
      error = assert_raises(Subject::Invalid) { Subject.faults(text, [issue(A)]) }
      assert_equal "#{Subject::PAGE} needs one line with the number of issues left out", error.message
    end
    saved = Subject.write(page([], "", 0), [issue(A)], [A])
    stale = saved.sub("#{GAP}1", "#{GAP}0")
    assert_equal ["The set of open issues left out does not match the page"], Subject.faults(stale, [])
  end

  def test_a_refusal_leaves_the_page_and_keeps_the_text_private
    untouched = page([], "", 0)
    assert_equal [1, "Line 2 of the excluded file is not OWNER/REPO#N\n", untouched], run_command(excluded: "#{A}\nsecret words\n")
    assert_equal [1, "Keep the excluded file outside the repository\n", untouched], run_command(excluded: "#{A}\n", inside: true)
    assert_equal [1, "silent\n", untouched], run_command(open: nil)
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
    [Net::HTTP.stub(:start, start) { Subject.answer("/repos/crimson-knight/grant/issues/1", key) }, asked]
  end

  def response(type, body)
    type.new("1.1", "", "").tap { |answer| answer.define_singleton_method(:body) { body } }
  end

  def test_github_is_asked_twice_before_it_counts_as_silent
    open = response(Net::HTTPOK, '{"state":"open"}')
    closed = response(Net::HTTPOK, '{"state":"closed"}')
    missing = response(Net::HTTPNotFound, '{"message":"Not Found"}')
    broken = response(Net::HTTPOK, "<html>")
    assert_equal [{"state" => "open"}, 1], ask([open])
    assert_equal [{"state" => "open"}, 1], ask([open], false)
    assert_equal [{"state" => "closed"}, 2], ask([Errno::ECONNREFUSED.new, closed])
    assert_equal [{"state" => "open"}, 2], ask([broken, open])
    assert_equal [nil, 2], ask([missing, missing])
    assert_equal [nil, 2], ask([Net::ReadTimeout.new, SocketError.new])
  end
end
