# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "rfc_map"

class RfcMapTest < Minitest::Test
  SPEC = "spec/example_spec.cr"
  ISSUE = "[#1870](https://github.com/amberframework/amber/issues/1870)"
  DECISION = "[record](decisions/0001-example.md)"

  def setup
    @open = true
    @map = RfcMap.new { |number| @open && number == "1870" }
  end

  # Keep the outside file and the fixture repository in one disposable directory.
  def in_repo
    Dir.mktmpdir do |root|
      Dir.mkdir("#{root}/repo")
      Dir.chdir("#{root}/repo") do
        Dir.mkdir("spec")
        Dir.mkdir("docs")
        Dir.mkdir("docs/decisions")
        File.write("docs/decisions/0001-example.md", "Decision")
        File.write(SPEC, "describe \"limit\" do\n  value.should eq 4\n  it \"accepts 4\" do\n")
        yield
      end
    end
  end

  def link(number = 3, path = SPEC)
    "[#{path}:#{number}](../#{path}#L#{number})"
  end

  def row(status = "yes", gap = "-", links = link)
    "| Field | §1 | source | #{links} | 4 | #{status} | #{gap} |"
  end

  def document(*rows)
    [RfcMap::START, RfcMap::FINISH, "## RFC 1234: Example", RfcMap::HEADER, RfcMap::DIVIDER,
     *rows, "", "| Other | supplemental table |"].join("\n")
  end

  def refuses(text, message)
    error = assert_raises(ArgumentError) { @map.render(text) }
    assert_equal message, error.message
  end

  def refuses_row(bad_row, message)
    refuses(document(bad_row), "docs/rfc-map.md:6: #{message}")
  end

  def test_first_and_last_lines_and_json_projection
    in_repo do
      text = document(row("yes", "-", "#{link(1)}<br>#{link(3)}"))
      markdown, json = @map.render(text)
      assert_equal [markdown, json], @map.render(markdown)
      assert_includes markdown, "| Total | 1 | 1 | 0 | 0 | 0 |"
      assert_equal [{ "rfc" => "RFC 1234", "section" => "§1", "feature" => "Field",
                      "status" => "yes", "spec" => "#{SPEC}:1", "issue" => nil,
                      "evidence" => { "#{SPEC}:1" => 'describe "limit" do', "#{SPEC}:3" => 'it "accepts 4" do' },
                      "source" => "source", "limits" => "4", "group" => "RFC 1234: Example" }], JSON.parse(json)
    end
  end

  def test_real_paths_and_parent_components
    in_repo do
      assert_includes @map.render(document(row)).last, "#{SPEC}:3"
      File.write("outside_spec.cr", File.read(SPEC))
      %w[spec/../spec/example_spec.cr spec/../outside_spec.cr].each do |path|
        refuses_row(row("yes", "-", link(1, path)), "outside spec directory: #{path}")
      end
      missing = "spec/missing_spec.cr"
      refuses_row(row("yes", "-", link(1, missing)), "missing spec file: #{missing}")
    end
  end

  def test_symlinks_are_checked_after_resolution
    in_repo do
      path = "spec/link_spec.cr"
      File.symlink("example_spec.cr", path)
      text = document(row("yes", "-", link(1, path)))
      assert_includes @map.render(text).last, "#{path}:1"
      Dir.mkdir("spec-other")
      %w[spec-other/sibling_spec.cr ../outside_spec.cr].each do |target|
        File.write(target, File.read(SPEC))
        File.unlink(path)
        File.symlink(File.expand_path(target), path)
        refuses(text, "docs/rfc-map.md:6: outside spec directory: #{path}")
      end
    end
  end

  def test_spec_directory_itself_must_stay_in_the_checkout
    in_repo do
      File.rename("spec", "../external")
      File.symlink("../external", "spec")
      refuses_row(row, "outside spec directory: #{SPEC}")
    end
  end

  def test_citation_bounds_and_every_link
    in_repo do
      [link(0), link.sub("#L3", "#L1"), "missing"].each do |invalid|
        refuses_row(row("yes", "-", invalid), "expected a spec link: #{invalid}")
      end
      [2, 4].each do |number|
        refuses_row(row("yes", "-", "#{link}<br>#{link(number)}"), "#{SPEC}:#{number} must cite an it or describe")
      end
    end
  end

  def test_all_statuses_and_counts_by_standard
    in_repo do
      text = document(row, row("partial", DECISION), "", "## RFC 5678", RfcMap::HEADER,
                      RfcMap::DIVIDER, row("no", ISSUE), row("n/a"))
      markdown, json = @map.render(text)
      assert_includes markdown, "| RFC 1234: Example | 2 | 1 | 1 | 0 | 0 |"
      assert_includes markdown, "| RFC 5678 | 2 | 0 | 0 | 1 | 1 |"
      assert_includes markdown, "| Total | 4 | 1 | 1 | 1 | 1 |"
      assert_includes markdown, "1 of 3 applicable rows labeled `yes` (33.3%)"
      assert_equal [nil, "docs/decisions/0001-example.md", 1870, nil], JSON.parse(json).map { |r| r["issue"] }
      ["pinned", ""].each { |status| refuses_row(row(status), "missing feature data or invalid boundary status") }
      refuses(document(row("n/a")), "no testable feature rows")
      refuses(document, "docs/rfc-map.md:6: empty feature table")
    end
  end

  def test_closed_issue_refuses_both_gap_states_and_a_decision_cannot_hide_it
    in_repo do
      %w[partial no].each do |status|
        @open = true
        assert_equal 1870, JSON.parse(@map.render(document(row(status, ISSUE))).last).first["issue"]
        refuses_row(row(status, ISSUE.gsub("1870", "1871")), "expected open issue #1871")
        @open = false
        refuses_row(row(status, ISSUE), "expected open issue #1870")
        refuses_row(row(status, DECISION).sub("Field", ISSUE), "expected open issue #1870")
      end
    end
  end

  def test_failed_issue_lookup_stops_generation_even_with_output
    in_repo do
      @map = RfcMap.new
      failed = Struct.new(:success?).new(false)
      Open3.stub(:capture2, ["true\n", failed]) do
        refuses_row(row("partial", ISSUE), "could not check issue #1870")
      end
    end
  end

  def test_missing_or_malformed_gap
    in_repo do
      %w[partial no].each do |status|
        ["-", DECISION.sub("example", "missing"), "#{ISSUE} extra", ISSUE.sub("#1870", "#1871")].each do |gap|
          refuses_row(row(status, gap), "missing decision or open issue for #{status}: #{gap}")
        end
      end
    end
  end

  def test_counts_markers_must_be_unique_and_ordered
    text = document(row)
    [RfcMap::START, RfcMap::FINISH].each do |marker|
      refuses(text.sub(marker, ""), "expected one counts section")
      refuses(text.sub(marker, marker * 2), "expected one counts section")
    end
    refuses([RfcMap::FINISH, RfcMap::START].join("\n"), "expected one counts section")
  end

  def test_feature_table_and_required_fields
    in_repo do
      refuses(document(row).sub(RfcMap::HEADER, ""), "docs/rfc-map.md:6: feature outside its table")
      refuses_row(row.sub(" | 4", ""), "malformed feature row")
      %w[Field §1 source 4].each do |field|
        refuses_row(row.sub(" #{field} ", "  "), "missing feature data or invalid boundary status")
      end
    end
  end

  def refuses_without_writing(text, line, message)
    File.write(RfcMap::MAP, text)
    File.write(RfcMap::JSON_MAP, "unchanged")
    [false, true].each do |check|
      error = assert_raises(ArgumentError) { @map.run(check: check) }
      assert_equal "docs/rfc-map.md:#{line}: #{message}", error.message
      assert_equal text, File.read(RfcMap::MAP)
      assert_equal "unchanged", File.read(RfcMap::JSON_MAP)
    end
  end

  def test_misplaced_feature_cannot_disappear_beside_a_valid_one
    in_repo do
      @open = false
      extra = row("partial", ISSUE)
      refuses_without_writing(document(row, " #{extra}"), 7, "malformed feature row")
      refuses_without_writing(document(row, "", extra.delete_prefix("| ")), 8, "feature outside its table")
      table = ["## RFC 1", RfcMap::HEADER, RfcMap::DIVIDER, extra].join("\n")
      refuses_without_writing("#{table}\n#{document(row)}", 2, "feature before end of counts")
      refuses_without_writing(document(row).sub(RfcMap::FINISH, "#{extra}\n#{RfcMap::FINISH}"),
                              2, "feature before end of counts")
      refuses_without_writing(document(row, extra), 7, "expected open issue #1870")
    end
  end

  def test_each_table_requires_its_own_heading_and_divider
    in_repo do
      ["", "##   ", "##"].each do |heading|
        refuses(document(row).sub("## RFC 1234: Example", heading), "docs/rfc-map.md:4: missing standard heading")
      end
      refuses(document(row, "", RfcMap::HEADER, RfcMap::DIVIDER, row), "docs/rfc-map.md:8: missing standard heading")
      refuses(document(row).sub(RfcMap::DIVIDER, ""), "docs/rfc-map.md:5: expected feature divider")
      refuses(document(row, RfcMap::HEADER), "docs/rfc-map.md:7: missing feature data or invalid boundary status")
      refuses(document(row).split("\n").first(5).join("\n"), "docs/rfc-map.md:5: incomplete feature table")
      refuses_row(row.sub("Field", "Field|other"), "malformed feature row")
      refuses(document(row, RfcMap::DIVIDER), "docs/rfc-map.md:7: malformed feature row")
      refuses(document(row, "", "## RFC 2", RfcMap::HEADER, RfcMap::DIVIDER),
              "docs/rfc-map.md:11: empty feature table")
    end
  end

  def test_whitespace_cannot_stand_for_a_feature_field
    in_repo do
      7.times do |index|
        cells = row.delete_prefix("| ").delete_suffix(" |").split(" | ")
        cells[index] = " \t"
        refuses_row("| #{cells.join(" | ")} |", "missing feature data or invalid boundary status")
      end
    end
  end

  def test_each_secondary_issue_must_use_the_same_canonical_link
    in_repo do
      %w[partial no].each do |status|
        other = ISSUE.gsub("1870", "2287")
        @map = RfcMap.new { |number| %w[1870 2287].include?(number) }
        text = document(row(status, ISSUE).sub("Field", "HTTP::Headers#add and #{other}"))
        assert_equal 1870, JSON.parse(@map.render(text).last).first["issue"]
        @map = RfcMap.new { |number| number == "1870" }
        refuses_without_writing(text, 6, "expected open issue #2287")
        ["[also](../../issues/2287)", "[x](/amberframework/amber/issues/2287)", "#2287",
         "[x](https://GitHub.com/AmberFramework/Amber/issues/2287)", "[x][closed]"].each do |link|
          refuses_without_writing(document(row(status, DECISION).sub("Field", link)), 6,
                                  "use canonical Amber issue links in gap rows")
        end
      end
    end
  end

  def test_command_line_accepts_generation_and_check_only
    in_repo do
      script = File.expand_path("rfc_map.rb", __dir__)
      File.write(RfcMap::MAP, document(row))
      [[], ["--check"]].each do |args|
        output, status = Open3.capture2e(RbConfig.ruby, script, *args)
        assert status.success?, output
      end
      output, status = Open3.capture2e(RbConfig.ruby, script, "--other")
      refute status.success?
      assert_equal "Usage: ruby scripts/rfc_map.rb [--check]\n", output
    end
  end

  def test_check_leaves_stale_outputs_untouched_and_generation_repairs_them
    in_repo do
      File.write(RfcMap::MAP, document(row))
      @map.run
      [RfcMap::MAP, RfcMap::JSON_MAP].each do |path|
        original = File.read(path)
        File.write(path, "stale\n" + original) if path == RfcMap::JSON_MAP
        File.write(path, original.sub("100.0%", "99.9%")) if path == RfcMap::MAP
        before = File.read(path)
        error = assert_raises(ArgumentError) { @map.run(check: true) }
        assert_equal "#{path} is stale. Run ruby scripts/rfc_map.rb", error.message
        assert_equal before, File.read(path)
        @map.run
        assert_equal original, File.read(path)
        @map.run(check: true)
      end
    end
  end
end
