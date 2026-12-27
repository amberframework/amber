# frozen_string_literal: true

require "yaml"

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
      first_use = steps.index do |step|
        step["run"].to_s.match?(%r{(?:^|\s)(?:make dependencies|(?:minecart|shards)(?:-alpha)?\s|(?:crystal(?:-alpha)?|"\$CRYSTAL")\s|(?:bash )?scripts/(?:coverage(?:_test)?|check_beta_contract|compiler_trial(?:_test)?)\.sh)})
      end
      raise "late install for #{name}" if first_use && first_use < index.first
      actual[name] = true
    end
  end
  raise "archive job roster differs: #{expected - actual.keys}, #{actual.keys - expected}" unless expected.sort == actual.keys.sort
  puts "Archive job roster passed for #{actual.size} jobs"
end
verify_archive_jobs([
  'ci.yml lock-checksums',
  'ci.yml crystal-alpha',
  'compiler-trial.yml sample',
  'coverage.yml measure',
  'coverage.yml coverage',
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
