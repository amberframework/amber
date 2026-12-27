# frozen_string_literal: true

require "minitest/autorun"
require "yaml"
require_relative "ci_spec_parts"

class SlotPartsTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  FILE = "spec/amber/server/request_slot_leak_fuzz_spec.cr"
  JOBS = YAML.safe_load(File.read(File.join(ROOT, ".github/workflows/ci.yml")), aliases: true).fetch("jobs")

  def test_parallel_groups
    {"test" => "crystal-1.22.1", "crystal-alpha" => "crystal-alpha"}.each do |job, compiler|
      parts = CiSpecParts.matrix(compiler, "pull_request", ROOT)
      groups = parts.select { |part| part["files"].split.include?(FILE) }
      assert_equal 2, groups.size, "each compiler runs two parallel groups"
      assert_equal %w[slot_pairs slot_writers], groups.map { |part| part.fetch("omit") }.sort
      assert_equal 1, groups.map { |part| part.fetch("seed") }.uniq.size
      assert_includes 0..(2**64 - 1), Integer(groups.first["seed"])
      command = JOBS[job]["steps"].find { |step| step["name"] == "Run specs" }
      assert_includes command["run"], 'export AMBER_SLOT_FUZZ_SEED="$SLOT_SEED"'
      assert_includes command["run"], '--tag "~$SLOT_OMIT"'
      assert_equal "${{ matrix.part.omit }}", JOBS[job]["env"]["SLOT_OMIT"]
      assert_equal "${{ matrix.part.seed }}", JOBS[job]["env"]["SLOT_SEED"]
      assert_empty CiSpecParts.matrix(compiler, nil, ROOT).first.keys & %w[seed omit]
    end
  end

  def test_seed_edges
    loads = CiSpecParts.plan([FILE], [], {}, {}, 2)
    [0, 2**64 - 1].each do |seed|
      assert_equal [seed.to_s] * 2, CiSpecParts.matrix_entries(loads, seed).map { |entry| entry["seed"] }
    end
    [nil, -1, 2**64].each do |seed|
      error = assert_raises(CiSpecParts::PlanError) { CiSpecParts.matrix_entries(loads, seed) }
      assert_equal "invalid slot seed", error.message
    end
  end

  def test_one_part_keeps_the_full_file
    loads = CiSpecParts.plan([FILE], [], {}, {}, 1)
    assert_nil CiSpecParts.verify(loads, [FILE], [])
    assert_equal [{"label" => ", part 1 of 1", "files" => FILE, "steps" => ""}], CiSpecParts.matrix_entries(loads)
    assert_refused([loads.first.merge("files" => [FILE, FILE])], "expected one slot file in part 1, got 2")
    loads.first["omit"] = "slot_pairs"
    assert_refused(loads, "unexpected slot group in part 1")
  end

  def assert_refused(loads, message)
    error = assert_raises(CiSpecParts::PlanError) { CiSpecParts.matrix_entries(loads, 0) }
    assert_equal message, error.message
    error = assert_raises(CiSpecParts::PlanError) { CiSpecParts.verify(loads, [FILE], []) }
    assert_equal message, error.message
  end

  def test_only_complementary_groups_can_run_in_parallel
    first, second = CiSpecParts.plan([FILE], [], {}, {}, 2)
    assert_nil CiSpecParts.verify([first, second], [FILE], [])
    other = {"files" => ["spec/other_spec.cr"], "steps" => []}
    assert_refused([first, first], "slot groups in more than one part: slot_pairs")
    assert_refused([first, other], "slot groups in no part: slot_writers")
    assert_refused([other, second], "slot groups in no part: slot_pairs")
    assert_refused([first, second.merge("omit" => "other")], "unknown slot group in part 2")
    assert_refused([first, second.merge("omit" => nil)], "unknown slot group in part 2")
    assert_refused([first, second.merge("files" => [])], "expected one slot file in part 2, got 0")
    assert_refused([first.merge("files" => [FILE, FILE]), second], "expected one slot file in part 1, got 2")
    assert_refused([first, second, {"files" => [FILE], "steps" => []}], "untagged slot file in part 3")
    assert_refused([first, second.reject { |key, _| key == "omit" }], "untagged slot file in part 2")
    error = assert_raises(CiSpecParts::PlanError) { CiSpecParts.verify([other, other], [FILE], []) }
    assert_equal "slot groups in no part: slot_pairs, slot_writers", error.message
  end

  def test_inventory_rejects_a_missing_or_repeated_example
    examples = %w[pairs writers]
    error = assert_raises(CiSpecParts::PlanError) { CiSpecParts.verify_once("examples", examples, ["pairs"]) }
    assert_equal "examples in no part: writers", error.message
    error = assert_raises(CiSpecParts::PlanError) { CiSpecParts.verify_once("examples", examples, examples + ["pairs"]) }
    assert_equal "examples in more than one part: pairs", error.message
  end

  def test_inventory
    # Each example inherits its group. The suspended-writer case runs twice.
    source = File.read(File.join(ROOT, FILE))
    groups = source.scan(/^  describe "request slot leak fuzz .*?", tags: "(\w+)" do\n(.*?)^  end$/m)
    selected = %w[slot_pairs slot_writers].flat_map do |omit|
      groups.reject { |tag, _| tag == omit }.map(&:last)
    end
    examples = ->(text) { text.scan(/^ +it ".*" do$/).sort }
    assert_nil CiSpecParts.verify_once("examples", examples.call(source), examples.call(selected.join))
    assert_equal examples.call(source), examples.call(selected.join), "every example runs exactly once"
    assert_equal 12, examples.call(source).size
    assert_includes source, "{false, true}.each do |exhausted|"
    assert_equal ["run_fuzz", 'run_fuzz(Fiber::ExecutionContext::Parallel.new("slot-fuzz", 4), 1_u64)',
                  'run_fuzz(Fiber::ExecutionContext::Parallel.new("slot-fuzz-writers", 4), 3_u64, several_writers: true)'],
                 selected.join.lines.map(&:strip).grep(/^run_fuzz/).sort
    assert_includes selected.join, "Random::PCG32.new(SlotFuzz.seed &+ 2)"
    assert_includes source, "Random::PCG32.new(SlotFuzz.seed &+ seed_offset)"
  end
end
