# frozen_string_literal: true

require "minitest/autorun"
require "yaml"
require "tmpdir"
require_relative "ci_spec_parts"
require_relative "slot_parts_test"

class CiSpecPartsTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  JOBS = YAML.safe_load(File.read(File.join(ROOT, ".github/workflows/ci.yml")), aliases: true).fetch("jobs")
  SPLIT_JOBS = {"test" => "crystal-1.22.1", "crystal-alpha" => "crystal-alpha"}.freeze
  FILES = %w[spec/a_spec.cr spec/b_spec.cr spec/c_spec.cr spec/d_spec.cr spec/e_spec.cr].freeze

  def plan(file_seconds, steps: [], step_seconds: {}, parts: 3, files: FILES)
    CiSpecParts.plan(files, steps, file_seconds, step_seconds, parts)
  end

  def test_every_file_and_step_lands_in_exactly_one_part
    loads = plan({"spec/a_spec.cr" => 5, "spec/b_spec.cr" => 4}, steps: %w[contract format],
                 step_seconds: {"contract" => 3})
    assert_equal FILES, loads.flat_map { |load| load["files"] }.sort
    assert_equal %w[contract format], loads.flat_map { |load| load["steps"] }.sort
  end

  def test_a_file_heavier_than_an_even_share_runs_alone
    times = {"spec/a_spec.cr" => 540, "spec/b_spec.cr" => 100, "spec/c_spec.cr" => 90,
             "spec/d_spec.cr" => 80, "spec/e_spec.cr" => 70}
    loads = plan(times)
    assert_equal [["spec/a_spec.cr"], ["spec/b_spec.cr", "spec/e_spec.cr"], ["spec/c_spec.cr", "spec/d_spec.cr"]],
                 loads.map { |load| load["files"] }
    assert_equal [540.0, 170.0, 170.0], loads.map { |load| load["seconds"] }
  end

  def test_the_plan_is_the_same_for_equal_times_and_any_input_order
    first = plan({}, steps: %w[format contract])
    assert_equal first, plan({}, steps: %w[contract format], files: FILES.reverse)
    assert_equal [%w[spec/a_spec.cr spec/d_spec.cr], %w[spec/b_spec.cr spec/e_spec.cr], %w[spec/c_spec.cr]],
                 first.map { |load| load["files"] }
  end

  # A new spec file has no recorded time; it weighs the median recorded time.
  # A recorded file that no longer exists is left out of the plan.
  def test_unrecorded_files_weigh_the_median_and_stale_entries_are_ignored
    times = {"spec/a_spec.cr" => 10, "spec/b_spec.cr" => 20, "spec/c_spec.cr" => 30,
             "spec/gone_spec.cr" => 999}
    loads = plan(times, parts: 1)
    assert_equal FILES, loads.first["files"]
    assert_equal 10.0 + 20 + 30 + 20 + 20, loads.first["seconds"]
  end

  def test_part_count_boundaries
    assert_equal 1, plan({}, parts: 1).size
    assert_equal 5, plan({}, parts: 5).size
    assert_equal [0, 1, 1, 1, 1, 1], plan({}, parts: 6).map { |load| load["files"].size }.sort
    error = assert_raises(CiSpecParts::PlanError) { plan({}, parts: 0) }
    assert_equal "parts must be at least 1, got 0", error.message
  end

  # The check the selector job runs on every plan: it fails the job when a
  # file is in no part, in two parts, or is not a spec file of the suite.
  def test_verify_refuses_a_file_in_no_part_or_in_two
    good = [{"files" => %w[spec/a_spec.cr], "steps" => %w[format]}, {"files" => %w[spec/b_spec.cr], "steps" => []}]
    files = %w[spec/a_spec.cr spec/b_spec.cr]
    assert_nil CiSpecParts.verify(good, files, %w[format])
    twice = [good[0], {"files" => %w[spec/a_spec.cr spec/b_spec.cr], "steps" => []}]
    error = assert_raises(CiSpecParts::PlanError) { CiSpecParts.verify(twice, files, %w[format]) }
    assert_equal "files in more than one part: spec/a_spec.cr", error.message
    none = [good[0], {"files" => [], "steps" => []}]
    error = assert_raises(CiSpecParts::PlanError) { CiSpecParts.verify(none, files, %w[format]) }
    assert_equal "files in no part: spec/b_spec.cr", error.message
    extra = [good[0], {"files" => %w[spec/b_spec.cr spec/x_spec.cr], "steps" => []}]
    error = assert_raises(CiSpecParts::PlanError) { CiSpecParts.verify(extra, files, %w[format]) }
    assert_equal "files not in the suite: spec/x_spec.cr", error.message
    error = assert_raises(CiSpecParts::PlanError) { CiSpecParts.verify(good, files, %w[format contract]) }
    assert_equal "steps in no part: contract", error.message
    stepped_twice = [good[0], {"files" => %w[spec/b_spec.cr], "steps" => %w[format]}]
    error = assert_raises(CiSpecParts::PlanError) { CiSpecParts.verify(stepped_twice, files, %w[format]) }
    assert_equal "steps in more than one part: format", error.message
  end

  # A part with no file would run `crystal spec` with no arguments: the whole suite.
  def test_a_part_with_no_spec_file_is_refused
    loads = plan({}, parts: 5)
    assert_equal ", part 5 of 5", CiSpecParts.matrix_entries(loads).last["label"]
    error = assert_raises(CiSpecParts::PlanError) { CiSpecParts.matrix_entries(plan({}, parts: 6)) }
    assert_equal "part 6 of 6 has no spec file", error.message
  end

  def test_spec_paths_that_reach_the_shell_are_plain_words
    %w[spec/amber/a_spec.cr spec/scripts/contributing/x-y_spec.cr spec/a.b_spec.cr].each do |path|
      assert_match CiSpecParts::SAFE_PATH, path
    end
    ["spec/a b_spec.cr", "spec/$(x)_spec.cr", "spec/a;b_spec.cr", "spec/*_spec.cr", "spec/a_spec.cr\n",
     "src/a_spec.cr", "spec/a_spec.rb", "spec/a_spec.cr x"].each do |path|
      refute_match CiSpecParts::SAFE_PATH, path
    end
  end

  # The real suite: a pull request gets every spec file once across the parts;
  # any other event gets one part with no file list, which runs `crystal spec`
  # on the whole suite, and every step.
  def test_matrix_for_the_repository
    files = CiSpecParts.spec_files(ROOT)
    assert_equal Dir.chdir(ROOT) { Dir["spec/**/*_spec.cr"].sort }, files
    CiSpecParts::TOOLCHAINS.each do |toolchain, config|
      steps = config.fetch("steps")
      parts = CiSpecParts.matrix(toolchain, "pull_request", ROOT)
      count = config.fetch("parts")
      assert_equal (1..count).map { |index| ", part #{index} of #{count}" }, parts.map { |part| part["label"] }
      expected = files + [CiSpecParts::SLOT]
      assert_equal expected.sort, parts.flat_map { |part| part["files"].split }.sort
      assert_equal steps.sort, parts.flat_map { |part| part["steps"].split("|").reject(&:empty?) }.sort
      %w[push workflow_dispatch schedule].push(nil).each do |event|
        assert_equal [{"label" => "", "files" => "", "steps" => "|#{steps.join('|')}|"}],
                     CiSpecParts.matrix(toolchain, event, ROOT), event.inspect
      end
    end
  end

  def test_recorded_times_name_every_toolchain_and_step
    recorded_times = CiSpecParts.times
    CiSpecParts::TOOLCHAINS.each do |toolchain, config|
      refute_empty recorded_times.dig("files", toolchain), toolchain
      assert_equal config["steps"].sort, recorded_times.dig("steps", toolchain).keys.sort, toolchain
    end
  end

  def test_junit_times_add_up_per_spec_file
    files = %w[spec/amber/a_spec.cr spec/amber/spec/b_spec.cr]
    xml = <<~XML
      <testsuite>
        <testcase file="/home/runner/work/amber/amber/spec/amber/a_spec.cr" classname="x" name="one" line="3" time="1.5">
        </testcase>
        <testcase file="/__w/amber/amber/amber/spec/amber/a_spec.cr" classname="x" name="two" line="9" time="2.25"/>
        <testcase file="/tmp/spec/amber/spec/b_spec.cr" classname="y" name="three" time="4e-1"/>
        <testcase file="/__w/amber/amber/spec/support/macros.cr" classname="z" name="four" time="7"/>
      </testsuite>
    XML
    seconds, unmatched = CiSpecParts.seconds_from_junit(xml, files)
    assert_equal({"spec/amber/a_spec.cr" => 3.75, "spec/amber/spec/b_spec.cr" => 0.4}, seconds)
    assert_equal({"/__w/amber/amber/spec/support/macros.cr" => 7.0}, unmatched)
  end

  def test_github_output_lines
    lines = CiSpecParts.github_output("pull_request", ROOT).lines(chomp: true)
    assert_equal %w[test_parts alpha_parts parts_complete], lines.map { |line| line.split("=", 2).first }
    assert_equal "parts_complete=true", lines.last
    assert_equal [3, 2], lines[0..1].map { |line| JSON.parse(line.split("=", 2).last).size }
  end

  # The workflow side: each split job reads its planner output, falls back to
  # the same single part a push gets, and runs each planned step only in the
  # part that holds it.
  def test_split_jobs_read_their_parts
    outputs = JOBS.fetch("changes").fetch("outputs")
    SPLIT_JOBS.each do |id, toolchain|
      job = JOBS.fetch(id)
      output = CiSpecParts::TOOLCHAINS.fetch(toolchain).fetch("output")
      assert_equal "${{ steps.parts.outputs.parts_complete == 'true' && steps.parts.outputs.#{output} || '' }}",
                   outputs.fetch(output)
      fallback = JSON.generate(CiSpecParts.matrix(toolchain, "push", ROOT))
      assert_equal "${{ fromJSON(needs.changes.outputs.#{output} || '#{fallback}') }}",
                   job.dig("strategy", "matrix", "part")
      # One failing part does not cancel the others, so a run shows every failure.
      assert_equal false, job.dig("strategy", "fail-fast")
      assert_equal "${{ matrix.part.files }}", job.dig("env", "SPEC_FILES")
      assert_equal "${{ matrix.part.steps }}", job.dig("env", "SPEC_STEPS")
      guarded = job.fetch("steps").filter_map { |step| step["if"].to_s[/contains\(env\.SPEC_STEPS, '\|([a-z0-9-]+)\|'\)/, 1] }
      # http2-mt is listed only by the whole-suite jobs that share the 1.22.1 job's steps.
      shared = id == "test" ? %w[http2-mt] : []
      assert_equal (CiSpecParts::TOOLCHAINS.fetch(toolchain).fetch("steps") + shared).sort, guarded.uniq.sort, id
      run = job.fetch("steps").find { |step| step["name"] == "Run specs" }.fetch("run")
      assert_equal 'crystal spec --junit_output .spec-timings/junit.xml "$@" $SPEC_FILES', run.lines.last.strip
    end
    steps = JOBS.fetch("changes").fetch("steps")
    parts = steps.find { |step| step["id"] == "parts" }
    assert_equal 'ruby scripts/ci_spec_parts.rb github-output >> "$GITHUB_OUTPUT"', parts["run"]
    assert_equal({"EVENT_NAME" => "${{ github.event_name }}"}, parts["env"])
    assert_includes steps.map { |step| step["run"] }, "ruby scripts/ci_spec_parts_test.rb"
  end

  # Jobs that run whole list every step they share with the split job.
  def test_whole_suite_jobs_run_every_step_once
    %w[test-floor test-macos].each do |id|
      env = JOBS.fetch(id).fetch("env")
      assert_equal "", env["SPEC_FILES"], id
      assert_equal "|contract|format|http2-mt|", env["SPEC_STEPS"], id
    end
    names = JOBS.fetch("test").fetch("steps").select { |step| step["if"].to_s.include?("SPEC_STEPS") }
                .to_h { |step| [step["if"][/'\|([a-z0-9-]+)\|'/, 1], step["name"]] }
    assert_equal "Exercise HTTP/2 on four workers with execution contexts", names.fetch("http2-mt")
    orphaned = JOBS.fetch("test").fetch("steps").find { |step| step["name"].start_with?("Exercise orphaned") }
    assert_equal "crystal spec -Dpreview_mt -Dexecution_context spec/amber/http2 spec/amber/server/connection_limit_spec.cr spec/amber/jobs/worker_restart_spec.cr", orphaned["run"].lines[2].strip
    http2 = JOBS.fetch("test").fetch("steps").find { |step| step["name"] == names.fetch("http2-mt") }
    assert_equal "crystal spec -Dpreview_mt -Dexecution_context spec/amber/http2 spec/amber/server/connection_limit_spec.cr spec/amber/jobs/worker_restart_spec.cr", http2["run"]
    assert_equal orphaned["env"], http2["env"]
  end

  # crystal-alpha runs the same four-worker command as the 1.22.1 job, once
  # per run: in exactly one part on a pull request and in the whole run on
  # every other event (#2120).
  def test_crystal_alpha_runs_the_four_worker_step_once
    command = "crystal spec -Dpreview_mt -Dexecution_context spec/amber/http2 spec/amber/server/connection_limit_spec.cr spec/amber/jobs/worker_restart_spec.cr"
    step = JOBS.fetch("crystal-alpha").fetch("steps").find { |item| item["if"] == "contains(env.SPEC_STEPS, '|http2-mt|')" }
    refute_nil step
    assert_equal "Exercise HTTP/2 on four workers with execution contexts", step["name"]
    assert_equal command, step["run"]
    assert_equal({"CRYSTAL" => "crystal", "CRYSTAL_WORKERS" => "4"}, step["env"])
    assert_equal "amber", step["working-directory"]
    assert_equal 14, step["timeout-minutes"]
    parts = CiSpecParts.matrix("crystal-alpha", "pull_request", ROOT)
    assert_equal 1, parts.count { |part| part["steps"].include?("|http2-mt|") }
    assert_includes CiSpecParts.matrix("crystal-alpha", "push", ROOT).first["steps"], "|http2-mt|"
  end

  # A hung spec holds one of the org's shared runners only until its job's
  # timeout, about twice the measured time (decision 0042).
  def test_every_spec_job_has_a_timeout
    expected = {"test" => "${{ matrix.part.label == '' && 60 || 25 }}", "test-macos" => 60, "test-floor" => 60,
                "crystal-alpha" => "${{ matrix.part.label == '' && 60 || 45 }}"}
    assert_equal expected, expected.keys.to_h { |id| [id, JOBS.fetch(id)["timeout-minutes"]] }
  end

  def test_fixture_compiles_cannot_evict_suite_objects
    wrapper = File.join(ROOT, "scripts/ci_fixture_compiler.sh")
    Dir.mktmpdir do |root|
      compiler = File.join(root, "crystal")
      File.write(compiler, <<~'SH')
        #!/bin/sh
        printf '%s|%s|%s' "$CRYSTAL" "${CRYSTAL_CACHE_DIR:-}" "$*"
        exit 42
      SH
      File.chmod(0755, compiler)
      [nil, ""].each do |workspace|
        output, status = Open3.capture2e({"GITHUB_WORKSPACE" => workspace}, wrapper, "--version")
        assert_equal 2, status.exitstatus
        assert_equal "Missing fixture workspace\n", output
      end
      suite = File.join(root, "compiler-work")
      {suite => File.join(root, "fixture-work"), "explicit" => "explicit", nil => ""}.each do |given, expected|
        env = {"GITHUB_WORKSPACE" => root, "CRYSTAL_CACHE_DIR" => given,
               "PATH" => "#{root}:#{ENV.fetch('PATH')}", "CRYSTAL" => wrapper}
        output, status = Open3.capture2e(env, wrapper, "build", "fixture.cr")
        assert_equal 42, status.exitstatus
        assert_equal "crystal|#{expected}|build fixture.cr", output
      end
    end
  end

  def test_spec_data_belongs_to_the_exact_runner_and_successful_default_branch
    job = JOBS.fetch("crystal-alpha")
    steps = job.fetch("steps")
    named = steps.to_h { |step| [step["name"], step] }
    identity = steps.find { |step| step["id"] == "spec-data" }
    assert_equal job.dig("container", "image").split("@sha256:").last, identity.dig("env", "BUILD_IMAGE")
    assert_includes identity.dig("with", "script"), "compiler_data_test.js"
    select = steps.find { |step| step["id"] == "selected" }
    assert_includes select.dig("with", "script"), "context.eventName, context.ref, context.payload.repository.default_branch"
    run = named.fetch("Run specs").fetch("run")
    assert_equal "${{ steps.selected.outputs.directory }}", named.dig("Run specs", "env", "CRYSTAL_CACHE_DIR")
    assert_includes select.dig("with", "script"), "join(process.cwd(), 'compiler-work')"
    refute_includes run, "--incremental"
    restore = named.fetch("Restore compiler data")
    assert_equal true, restore.fetch("continue-on-error")
    assert_equal "${{ steps.selected.outputs.fixture }}", named.dig("Run specs", "env", "CRYSTAL")
    assert_includes select.dig("with", "script"), "ci_fixture_compiler.sh"
    assert_includes named.fetch("Check suite objects")["run"], "*.o"
    save = named.fetch("Save compiler data")
    assert_equal({"path" => "compiler-store", "key" => "${{ steps.spec-data.outputs.key }}"}, restore["with"])
    assert_equal restore["with"], save["with"]
    assert_equal "steps.selected.outputs.publish == 'true'", save["if"]
    assert_equal save["if"], named.fetch("Stage compiler data")["if"]
    order = [identity, restore, select, named.fetch("Run specs"), named.fetch("Check suite objects"),
             named.fetch("Stage compiler data"), save]
    assert_equal order, steps.select { |step| order.include?(step) }
  end

  def test_alpha_and_trial_install_the_same_verified_release_before_building
    trial = YAML.safe_load(File.read(File.join(ROOT, ".github/workflows/compiler-trial.yml")))
    alpha = JOBS.fetch("crystal-alpha")
    image = alpha.dig("container", "image")
    assert_match(/@sha256:[a-f0-9]{64}\z/, image)
    commit = "add764b787a6a1af0f31003e0e1c1cf263382b0e"
    installer = File.read(File.join(ROOT, "scripts/install_archives.sh"))
    assert_includes installer, commit
    [alpha, trial.fetch("jobs").fetch("sample")].each do |job|
      assert_equal image, job.dig("container", "image")
      assert_equal commit, job.dig("env", "CRYSTAL_ALPHA_COMMIT")
      steps = job.fetch("steps")
      refute steps.any? { |step| step["id"] == "alpha-build" || step.dig("with", "path") == "crystal-alpha/.build" }
      commands = steps.map { |step| step["run"].to_s }
      assert_equal 1, commands.count { |run| run.include?("bash scripts/install_archives.sh") }
      install = commands.index { |run| run.include?("bash scripts/install_archives.sh") }
      verify = commands.index { |run| run.include?("crystal-alpha/SOURCE_COMMIT.txt") }
      dependencies = commands.index { |run| run.include?("minecart install --frozen") }
      assert_operator install, :<, verify
      assert_operator verify, :<, dependencies
      assert_includes commands.fetch(verify), '"$CRYSTAL_ALPHA_COMMIT"'
    end
    assert_includes trial.dig("jobs", "sample", "steps").find { |step| step["id"] == "identity" }.fetch("run"),
                    "sha256sum crystal-alpha/libexec/agent-crystal-bin"
  end
end
