# frozen_string_literal: true

require "minitest/autorun"
require "yaml"
require_relative "coverage_parts"

class CoveragePartsTest < Minitest::Test
  SLOT = CiSpecParts::SLOT
  GROUPS = [["a"], ["b"], ["c"], [SLOT, "d"]].freeze

  def test_selection
    parts = CoverageParts.plan(GROUPS, GROUPS.flatten)
    assert_equal ["-", ["a"]], CoverageParts.select(parts, "1")
    assert_equal ["slot_writers", GROUPS.last], CoverageParts.select(parts, "5")
    [nil, "", "0", "6", "01", "1x"].each do |number|
      error = assert_raises(ArgumentError) { CoverageParts.select(parts, number) }
      assert_equal "expected part 1 through 5", error.message
    end
  end

  def test_ordered_halves_and_slot_placement
    %w[a b c].push(SLOT).permutation.each do |order|
      (1..4).each do |size|
        group = order.take(size)
        complete = CoverageParts.programs("-", group)
        assert_equal group, complete.flatten, "builds preserve every file in order"
        assert_equal [size / 2, size - size / 2].reject(&:zero?), complete.map(&:size)
        next unless group.include?(SLOT)

        assert_equal complete, CoverageParts.programs("~slot_writers", group)
        dedicated = CoverageParts.programs("slot_writers", group)
        assert_equal 1, dedicated.size, "the dedicated job builds just the slot half"
        assert_includes dedicated.first, SLOT
        assert_includes complete, dedicated.first
      end
    end
  end

  def test_workflow_measures_and_requires_every_part
    jobs = YAML.safe_load(File.read(File.join(__dir__, "../.github/workflows/coverage.yml")), aliases: true).fetch("jobs")
    parts = CoverageParts.plan(GROUPS, GROUPS.flatten)
    matrix = jobs.fetch("measure").dig("strategy", "matrix", "part")
    assert_includes matrix, "inputs.serial && '[0]' || '#{JSON.generate((1..parts.size).to_a)}'"
    assert_equal false, jobs.fetch("measure").dig("strategy", "fail-fast")
    gate = jobs.fetch("coverage")
    assert_equal "measure", gate.fetch("needs")
    assert_includes gate.fetch("if"), "!cancelled()"
    commands = gate.fetch("steps").map { |step| step["run"] }.compact.join("\n")
    assert_includes commands, "python3 scripts/coverage_merge.py reports #{parts.size} > coverage.json"
    assert_includes commands, 'test "${{ needs.measure.result }}" = success'
    assert_includes commands, "coverage_report.cr -- coverage.json .coverage-floor"
  end

  def test_inventory
    [GROUPS.take(3), GROUPS + [[SLOT]]].each do |groups|
      error = assert_raises(ArgumentError) { CoverageParts.plan(groups, GROUPS.flatten) }
      assert_equal "expected one slot file", error.message
    end
    [GROUPS.drop(1), GROUPS + [["e"]], [[], *GROUPS.drop(1)]].each do |groups|
      error = assert_raises(ArgumentError) { CoverageParts.plan(groups, groups.flatten) }
      assert_equal "expected four nonempty groups", error.message
    end
    error = assert_raises(CiSpecParts::PlanError) { CoverageParts.plan(GROUPS, GROUPS.flatten + ["lost"]) }
    assert_equal "files in no part: lost", error.message
  end

  def test_every_example_runs_once_in_its_original_group
    GROUPS.permutation.each do |groups|
      parts = CoverageParts.plan(groups, groups.flatten)
      assert_equal groups, parts.take(4).map(&:last)
      groups.each do |group|
        [nil, "other", *CiSpecParts::SLOT_SHARES.keys].each do |tag|
          selected = parts.count do |filter, program|
            next false unless group == program

            filter == "-" || (filter.start_with?("~") ? tag != filter[1..] : tag == filter)
          end
          assert_equal 1, selected, "every example runs once in its original program"
        end
      end
    end
  end
end
