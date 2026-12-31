# frozen_string_literal: true

require "yaml"

# Match the commands used by these jobs, including the absolute h2spec compiler.
TOOL = %r{(?:^|\s)(?:"?(?:[^\s"]+/)?(?:crystal|shards|minecart)(?:-alpha)?["']?|"\$CRYSTAL"|make dependencies|ruby scripts/check_install_set\.rb|(?:bash )?scripts/(?:coverage(?:_test)?|check_beta_contract|compiler_trial(?:_test)?)\.sh)(?:\s|$)}

def verify_install_order(name, steps, install)
  first_use = steps.index do |step|
    step["run"].to_s.lines.any? { |line| !line.lstrip.start_with?("#") && TOOL.match?(line) }
  end
  raise "no tool use found for #{name}" unless first_use
  raise "late install for #{name}" if first_use <= install
end

def verify_archive_jobs(expected)
  actual = {}
  Dir[".github/workflows/*.yml"].sort.each do |file|
    jobs = YAML.safe_load(File.read(file), aliases: true).fetch("jobs")
    jobs.each do |job, definition|
      steps = definition.fetch("steps", [])
      index = steps.each_index.select do |i|
        steps[i]["run"].to_s.lines.any? { |line| line.strip == "bash scripts/install_archives.sh" }
      end
      next if index.empty?
      name = "#{File.basename(file)} #{job}"
      raise "more than one installer for #{name}" unless index.size == 1
      verify_install_order(name, steps, index.first)
      actual[name] = true
    end
  end
  raise "archive job roster differs: #{expected - actual.keys}, #{actual.keys - expected}" unless expected.sort == actual.keys.sort
  puts "Archive job roster passed for #{actual.size} jobs"
end
verify_archive_jobs([
  'ci.yml linkage',
  'ci.yml linkage-macos',
  'ci.yml lock-checksums',
  'ci.yml crystal-alpha',
  'compiler-trial.yml sample',
  'coverage.yml measure',
  'coverage.yml coverage',
  'install-set.yml install-set',
])

# The planner checks that its entry point runs as a separate command.
changes = YAML.safe_load(File.read(".github/workflows/ci.yml"), aliases: true).fetch("jobs").fetch("changes")
commands = changes.fetch("steps").map { |step| step["run"] }
%w[ci_spec_parts_test archive_jobs_test].each do |test|
  raise "#{test} requires a separate CI step" unless commands.count("ruby scripts/#{test}.rb") == 1
end

trial = YAML.safe_load(File.read(".github/workflows/compiler-trial.yml"), aliases: true)
events = trial["on"] || trial.fetch(true)
raise "The trial must support a dispatch on a stack" unless events.key?("workflow_dispatch")
%w[scripts/install_archives.sh scripts/install_archives_test.sh].each do |file|
  raise "The trial must cover #{file}" unless events.dig("pull_request", "paths").include?(file)
end

def assert_order_refusal(steps, expected)
  message = begin
    verify_install_order("fixture", steps, 1)
    "accepted"
  rescue RuntimeError => error
    error.message
  end
  raise "expected #{expected}, got #{message}" unless message == expected
end

install = {"run" => "bash scripts/install_archives.sh"}
assert_order_refusal([{"run" => "# crystal run"}, install], "no tool use found for fixture")
['"$PWD/../crystal-alpha/bin/crystal" build --no-debug spec/fixtures/http2/h2spec_server.cr',
 "crystal run scripts/coverage_report.cr", "minecart install --frozen",
 "ruby scripts/check_install_set.rb --library amber"].each do |command|
  use = {"run" => command}
  assert_order_refusal([use, install], "late install for fixture")
  verify_install_order("fixture", [install, use], 0)
end
