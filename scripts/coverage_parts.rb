# frozen_string_literal: true

require_relative "ci_spec_parts"

# Keeps the same four debug programs as coverage_groups.sh. Repartitioning
# their files changes which Crystal specializations kcov can see.
module CoverageParts
  def self.plan(groups, files)
    slot = CiSpecParts::SLOT
    raise ArgumentError, "expected one slot file" unless groups.flatten.count(slot) == 1
    raise ArgumentError, "expected four nonempty groups" unless groups.size == 4 && groups.none?(&:empty?)

    CiSpecParts.verify_once("files", files, groups.flatten)
    # Give the heavier slot group its own job. The lighter job omits
    # that tag, so it also runs every unrelated example in this binary.
    loads = CiSpecParts.plan([slot], [], {}, {}, 2)
    tag = loads.min_by { |load| load.fetch("seconds") }.fetch("omit")
    parts = groups.map { |group| [group.include?(slot) ? "~#{tag}" : "-", group] }
    parts + [[tag, groups.find { |group| group.include?(slot) }]]
  end

  def self.select(parts, number)
    index = parts.each_index.find { |i| (i + 1).to_s == number }
    raise ArgumentError, "expected part 1 through #{parts.size}" unless index

    parts.fetch(index)
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    lines, status = Open3.capture2("scripts/coverage_groups.sh")
    abort "coverage: grouping failed" unless status.success?

    parts = CoverageParts.plan(lines.lines.map(&:split), CiSpecParts.spec_files("."))
    puts CoverageParts.select(parts, ARGV.one? ? ARGV.first : nil).join(" ")
  rescue ArgumentError, CiSpecParts::PlanError => error
    abort "coverage: #{error.message}"
  end
end
