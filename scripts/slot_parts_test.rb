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

  def test_inventory
    # Each example inherits its group. The suspended-writer case runs twice.
    source = File.read(File.join(ROOT, FILE))
    groups = source.scan(/^  describe "request slot leak fuzz .*?", tags: "(\w+)" do\n(.*?)^  end$/m)
    selected = %w[slot_pairs slot_writers].flat_map do |omit|
      groups.reject { |tag, _| tag == omit }.map(&:last)
    end
    examples = ->(text) { text.scan(/^ +it ".*" do$/).sort }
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
