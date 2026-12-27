# frozen_string_literal: true

# Splits each pull-request spec job into parts by spec file (decision 0042).
# ruby scripts/ci_spec_parts.rb github-output
# ruby scripts/ci_spec_parts.rb show crystal-1.22.1
# ruby scripts/ci_spec_parts.rb refresh crystal-1.22.1 junit.xml [junit.xml...]
require "json"
require "open3"
require "securerandom"

class CiSpecParts
  SLOT = "spec/amber/server/request_slot_leak_fuzz_spec.cr"
  # The several-writer example took 57% on both compilers in run 51973565016.
  # Each entry excludes the other group, leaving unrelated specs alone.
  SLOT_SHARES = {"slot_pairs" => 0.57, "slot_writers" => 0.43}.freeze
  TIMES_PATH = File.expand_path("ci_spec_times.json", __dir__)
  # One entry per toolchain that runs in parts on a pull request. `steps` are
  # the job's other steps that run in one part only; `output` names the
  # changes job output the workflow reads.
  TOOLCHAINS = {
    "crystal-1.22.1" => {"output" => "test_parts", "parts" => 3,
                         "steps" => %w[contract orphaned-reads format]},
    "crystal-alpha" => {"output" => "alpha_parts", "parts" => 2,
                        "steps" => %w[contract h2spec format http2-mt]}
  }.freeze
  # Spec paths reach a shell word list, so only these characters may appear.
  SAFE_PATH = %r{\Aspec/[A-Za-z0-9_./-]+_spec\.cr\z}
  class PlanError < StandardError; end

  # The files `crystal spec` runs with no arguments: spec/**/*_spec.cr.
  def self.spec_files(root)
    output, _, status = Open3.capture3("git", "-C", root, "ls-files", "-z", "--", ":(glob)spec/**/*_spec.cr",
                                       binmode: true)
    raise PlanError, "git ls-files failed" unless status.success?

    files = output.split("\0").sort
    raise PlanError, "no spec files found" if files.empty?

    files.each { |file| raise PlanError, "unsafe spec path: #{file.inspect}" unless SAFE_PATH.match?(file) }
    files
  end

  def self.times(path = TIMES_PATH)
    JSON.parse(File.read(path))
  end

  # Longest-processing-time first: the heaviest item goes to the lightest
  # part, ties broken by name and then by part number, so a plan is the same
  # on every run. A file with no recorded time weighs the median of the
  # recorded ones. A file heavier than an even share ends up alone.
  def self.plan(files, steps, file_seconds, step_seconds, parts)
    raise PlanError, "parts must be at least 1, got #{parts}" unless parts.is_a?(Integer) && parts >= 1

    known = files.filter_map { |file| file_seconds[file] }.sort
    default = known.empty? ? 1.0 : known[known.size / 2]
    split = files.include?(SLOT) && parts >= SLOT_SHARES.size
    ordinary = split ? files - [SLOT] : files
    weighted_items = ordinary.map { |file| [:file, file, file_seconds.fetch(file, default).to_f] } +
            steps.map { |step| [:step, step, step_seconds.fetch(step, 0).to_f] }
    weighted_items.sort_by! { |_, name, seconds| [-seconds, name] }
    loads = Array.new(parts) { {"files" => [], "steps" => [], "seconds" => 0.0} }
    if split
      SLOT_SHARES.each_with_index do |(omit, share), index|
        loads[index]["files"] << SLOT
        loads[index]["omit"] = omit
        loads[index]["seconds"] = file_seconds.fetch(SLOT, default) * share
      end
    end
    weighted_items.each do |kind, name, seconds|
      part = loads.each_with_index.min_by { |load, index| [load["seconds"], index] }.first
      part[kind == :file ? "files" : "steps"] << name
      part["seconds"] += seconds
    end
    loads.each do |load|
      load["files"].sort!
      load["steps"].sort!
    end
    verify(loads, files, steps)
    loads
  end

  def self.verify_once(key, expected, placed)
    twice = placed.tally.select { |_, count| count > 1 }.keys.sort
    raise PlanError, "#{key} in more than one part: #{twice.join(', ')}" unless twice.empty?

    missing = (expected - placed).sort
    raise PlanError, "#{key} in no part: #{missing.join(', ')}" unless missing.empty?

    extra = (placed - expected).sort
    raise PlanError, "#{key} not in the suite: #{extra.join(', ')}" unless extra.empty?
  end

  # Each exclusion selects one complementary group in exactly one job.
  # Check both the planner's output and the input to matrix serialization.
  def self.verify_slot_groups(loads, expected)
    split = expected && loads.size >= SLOT_SHARES.size
    groups = []
    loads.each_with_index do |load, index|
      count = load["files"].count(SLOT)
      if load.key?("omit")
        raise PlanError, "unexpected slot group in part #{index + 1}" unless split
        raise PlanError, "unknown slot group in part #{index + 1}" unless SLOT_SHARES.key?(load["omit"])
        raise PlanError, "expected one slot file in part #{index + 1}, got #{count}" unless count == 1

        groups << load["omit"]
      elsif count > 1
        raise PlanError, "expected one slot file in part #{index + 1}, got #{count}"
      elsif split && count > 0
        raise PlanError, "untagged slot file in part #{index + 1}"
      end
    end
    verify_once("slot groups", SLOT_SHARES.keys, groups) if split
    split
  end

  # Only the split file has more than one copy. Its groups were checked above.
  def self.verify(loads, files, steps)
    split = verify_slot_groups(loads, files.include?(SLOT))
    placed = loads.flat_map { |load| load["files"] }
    verify_once("files", files, split ? (placed - [SLOT]) + [SLOT] : placed)
    verify_once("steps", steps, loads.flat_map { |load| load["steps"] })
  end

  # The matrix the workflow reads. A pull request gets the parts; every other
  # event gets one part that runs `crystal spec` with no file list (the whole
  # suite) and every step.
  def self.matrix(toolchain, event, root, recorded_times = times)
    config = TOOLCHAINS.fetch(toolchain)
    steps = config.fetch("steps")
    unless event == "pull_request"
      return [{"label" => "", "files" => "", "steps" => "|#{steps.join('|')}|"}]
    end

    parts = config.fetch("parts")
    loads = plan(spec_files(root), steps, recorded_times.dig("files", toolchain) || {},
                 recorded_times.dig("steps", toolchain) || {}, parts)
    matrix_entries(loads, SecureRandom.random_number(2**64))
  end

  # An empty file list runs the whole suite, so every part must hold a file.
  def self.matrix_entries(loads, seed = nil)
    verify_slot_groups(loads, loads.any? { |load| load["files"].include?(SLOT) })
    loads.each_with_index.map do |load, index|
      raise PlanError, "part #{index + 1} of #{loads.size} has no spec file" if load["files"].empty?

      entry = {"label" => ", part #{index + 1} of #{loads.size}", "files" => load["files"].join(" "),
               "steps" => load["steps"].empty? ? "" : "|#{load['steps'].join('|')}|"}
      if load["omit"]
        raise PlanError, "invalid slot seed" unless seed.is_a?(Integer) && seed.between?(0, 2**64 - 1)

        entry.merge!("omit" => load["omit"], "seed" => seed.to_s)
      end
      entry
    end
  end

  def self.github_output(event, root)
    lines = TOOLCHAINS.map do |toolchain, config|
      "#{config.fetch('output')}=#{JSON.generate(matrix(toolchain, event, root))}"
    end
    (lines << "parts_complete=true").join("\n")
  end

  # Per-file seconds from JUnit reports: the sum of each file's example
  # times. A testcase's `file` is an absolute path on the runner; the
  # repository-relative spec path is the suffix that names a tracked file.
  def self.seconds_from_junit(xml, files)
    known = files.to_h { |file| [file, true] }
    seconds = Hash.new(0.0)
    unmatched = Hash.new(0.0)
    xml.scan(/<testcase\b[^>]*>/) do |tag|
      file = tag[/\bfile="([^"]*)"/, 1].to_s.gsub("&amp;", "&").gsub("&quot;", "\"")
      time = tag[/\btime="([0-9.eE+-]+)"/, 1].to_f
      relative = file.enum_for(:scan, %r{(?:\A|/)(?=spec/)}).map { Regexp.last_match.end(0) }
                     .map { |start| file[start..] }.find { |path| known[path] }
      relative ? seconds[relative] += time : unmatched[file] += time
    end
    [seconds, unmatched]
  end

  def self.refresh(toolchain, reports, root, path = TIMES_PATH)
    TOOLCHAINS.fetch(toolchain)
    files = spec_files(root)
    seconds = Hash.new(0.0)
    reports.each do |report|
      found, unmatched = seconds_from_junit(File.read(report), files)
      found.each { |file, time| seconds[file] += time }
      unmatched.each { |file, time| warn format("not a spec file, %.1f s left out: %s", time, file) }
    end
    raise PlanError, "no testcase times found" if seconds.empty?

    recorded_times = File.exist?(path) ? JSON.parse(File.read(path)) : {}
    recorded_times["files"] ||= {}
    recorded_times["files"][toolchain] = seconds.sort.to_h { |file, time| [file, time.round(1)] }
    File.write(path, JSON.pretty_generate(recorded_times) + "\n")
  end
end

if $PROGRAM_NAME == __FILE__
  root = File.expand_path("..", __dir__)
  begin
    case ARGV.shift
    when "github-output"
      puts CiSpecParts.github_output(ENV["EVENT_NAME"], root)
    when "show"
      toolchain = ARGV.fetch(0) { abort "usage: ci_spec_parts.rb show TOOLCHAIN" }
      config = CiSpecParts::TOOLCHAINS.fetch(toolchain)
      recorded_times = CiSpecParts.times
      CiSpecParts.plan(CiSpecParts.spec_files(root), config["steps"], recorded_times.dig("files", toolchain) || {},
                       recorded_times.dig("steps", toolchain) || {}, config["parts"]).each_with_index do |load, index|
        puts format("part %d: %d files, steps %s, %.0f s recorded", index + 1, load["files"].size,
                    load["steps"].join(" "), load["seconds"])
      end
    when "refresh"
      toolchain = ARGV.shift
      abort "usage: ci_spec_parts.rb refresh TOOLCHAIN JUNIT_XML..." if toolchain.nil? || ARGV.empty?
      CiSpecParts.refresh(toolchain, ARGV, root)
    else
      abort "usage: ci_spec_parts.rb github-output | show TOOLCHAIN | refresh TOOLCHAIN JUNIT_XML..."
    end
  rescue CiSpecParts::PlanError, KeyError, IndexError, SystemCallError, JSON::ParserError => error
    abort "ci_spec_parts.rb: #{error.message}"
  end
end
