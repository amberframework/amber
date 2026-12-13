# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "rbconfig"
require "tmpdir"

# Exercise the CLI with one example and one template row. The accompanying
# CI job also runs the complete template against the repository's real map.
class RFC9112BoundariesTest < Minitest::Test
  SCRIPT = "scripts/rfc_9112_boundaries.rb"
  SPEC = "spec/amber/server/rfc_9112_spec.cr"
  REGION = "<!-- BEGIN RFC 9112 boundaries -->\n<!-- END RFC 9112 boundaries -->"
  ROW = "| Test | Range | Source | [[lower]] | [[lower]] | [[lower]] |"
  COUNTS = "4 rows: 1 yes, 1 partial, 1 no, 1 n/a."
  USAGE = "Usage: ruby scripts/rfc_9112_boundaries.rb check|write"

  def setup
    @root = Dir.mktmpdir
    FileUtils.mkdir_p(%w[scripts docs spec/amber/server spec/amber/http2 spec/amber/router/constraints].map { |dir| file(dir) })
    original = File.read(File.expand_path("rfc_9112_boundaries.rb", __dir__))
    program, separator, table = original.partition("__END__\n")
    File.write(file(SCRIPT), program + separator + table.lines.first(2).join + ROW + "\n")
    program.scan(%r{spec/amber/[\w/]+_spec\.cr}).uniq.each { |path| File.write(file(path), "") }
    put_source(%(  it "lower edge" do\n  end\n))
    put_document(<<~MAP)
      ## Counts

      #{COUNTS}

      ## Contents

      - [Example](#example) (4 rows)

      ## Example

      | Feature | RFC section | Source | Specs | Limits | Boundary-tested | Gap issue |
      |---|---|---|---|---|---|---|
      | A | X | source | test | one\\|two | yes (both edges) | - |
      | B | X | source | test | zero | partial: one edge | - |
      | C | X | source | none | zero | no | - |
      | D | X | source | none | none | n/a | - |

      #{REGION}
    MAP
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_one_example_and_one_region_round_trip
    run_ok("write")
    written = document
    assert_includes written, "(../#{SPEC}#L1 \"lower edge\")"
    assert_includes written, COUNTS
    assert_equal "1 RFC 9112 rows, 1 distinct spec references\n", run_ok("check")
    run_ok("write")
    assert_equal written, document
  end

  def test_rejects_missing_or_extra_command_arguments
    [[], ["edit"], ["check", "write"]].each { |args| refused(USAGE, *args) }
  end

  def test_zero_matching_examples
    put_source("")
    refused('Expected one spec for "lower", found 0', "write")
  end

  def test_two_matching_examples
    put_source(File.read(file(SPEC)) + %(  it "lower second edge" do\n  end\n))
    refused('Expected one spec for "lower", found 2', "write")
  end

  def test_missing_or_duplicate_region
    original = document
    ["", REGION + "\n" + REGION].each do |replacement|
      put_document(original.sub(REGION, replacement))
      refused("Expected one RFC 9112 boundary table", "write")
    end
  end

  def test_unpaired_or_reversed_markers_leave_the_document_intact
    original = document
    opening, closing = REGION.split("\n")
    malformed = [
      opening, closing, "#{closing}\n#{opening}",
      "#{opening}\nPreserve this paragraph.\n#{REGION}",
      "#{REGION}\nPreserve this paragraph.\n#{closing}",
      "#{opening}\n#{REGION}\n#{closing}",
      " #{REGION}", "#{REGION} extra text"
    ]
    malformed.each do |replacement|
      put_document(original.sub(REGION, replacement))
      %w[check write].each { |command| refused("Expected one RFC 9112 boundary table", command) }
    end
  end

  def test_uncited_or_unnamed_example
    put_source(File.read(file(SPEC)) + %(  it "extra" do\n  end\n))
    refused("Missing RFC 9112 boundary rows for extra", "check")
    put_source("  it do\n  end\n")
    refused("Expected a named example at #{SPEC}:1", "check")
  end

  def test_missing_boundary_reference
    broken_row = ROW.sub("[[lower]]", "missing")
    File.write(file(SCRIPT), File.read(file(SCRIPT)).sub(ROW, broken_row))
    refused("Each boundary cell needs a spec reference in #{broken_row}", "write")
  end

  def test_requires_all_six_cells_and_both_table_delimiters
    original = File.read(file(SCRIPT))
    short = ROW.sub(" | [[lower]]", "")
    [short, ROW + "|", ROW + "     |", ROW + " extra |", ROW.delete_prefix("|"), ROW.delete_suffix("|")].each do |row|
      File.write(file(SCRIPT), original.sub(ROW, row))
      %w[write check].each { |command| refused("Each boundary cell needs a spec reference in #{row}", command) }
    end
  end

  def test_requires_input_range_and_source_in_every_row
    original = File.read(file(SCRIPT))
    %w[Test Range Source].each do |cell|
      ["", " "].each do |replacement|
        row = ROW.sub(cell, replacement)
        File.write(file(SCRIPT), original.sub(ROW, row))
        %w[check write].each { |command| refused("Missing RFC 9112 input, range or source in #{row}", command) }
      end
    end
  end

  def test_stale_generated_text
    run_ok("write")
    put_document(document.sub("#L1 ", "#L2 "))
    refused("Stale RFC 9112 boundaries. Run ruby scripts/rfc_9112_boundaries.rb write", "check")
    run_ok("write")
    run_ok("check")
  end

  def test_reclassifying_a_feature_renews_the_counts
    run_ok("write")
    put_document(document.sub("yes (both edges)", "partial: more tests needed"))
    refused("Stale RFC map counts. Run ruby scripts/rfc_9112_boundaries.rb write", "check")
    run_ok("write")
    assert_includes document, "4 rows: 0 yes, 2 partial, 1 no, 1 n/a."
    run_ok("check")
  end

  def test_missing_or_duplicate_summary
    original = document
    ["", COUNTS + "\n" + COUNTS].each do |replacement|
      put_document(original.sub(COUNTS, replacement))
      refused("Expected one RFC map counts line", "write")
    end
  end

  def test_unrecognized_or_empty_coverage
    original = document
    ["", "yesish"].each do |status|
      put_document(original.sub("yes (both edges)", status))
      refused("Invalid Boundary-tested value on line 13", "write")
    end
  end

  def test_missing_or_extra_feature
    original = document
    row = original.lines.find { |line| line.start_with?("| A |") }
    refute_nil row
    ["", row * 2].each do |replacement|
      put_document(original.sub(row) { replacement })
      refused("RFC map feature total disagrees with Contents", "write")
    end
  end

  private

  def file(path)
    File.join(@root, path)
  end

  def document
    File.read(file("docs/rfc-map.md"))
  end

  def put_document(value)
    File.write(file("docs/rfc-map.md"), value)
  end

  def put_source(value)
    File.write(file(SPEC), value)
  end

  def run_ok(command)
    out, err, status = Open3.capture3(RbConfig.ruby, file(SCRIPT), command)
    assert status.success?, err
    assert_empty err
    out
  end

  def refused(message, *args)
    before = document
    out, err, status = Open3.capture3(RbConfig.ruby, file(SCRIPT), *args)
    assert_equal 1, status.exitstatus, out
    assert_empty out
    assert_equal message + "\n", err
    assert_equal before, document
  end
end
