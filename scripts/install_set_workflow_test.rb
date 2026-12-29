# frozen_string_literal: true

require "digest"
require "json"
require "minitest/autorun"
require "open3"
require "tmpdir"
require "yaml"

class InstallSetWorkflowTest < Minitest::Test
  WORKFLOWS = File.expand_path("../.github/workflows", __dir__)
  SHA = "a" * 40
  GRANT = "grant=0.33.0@" + "b" * 40
  OTHER = "asset_pipeline=0.46.0@" + "c" * 40
  VERSION = "2.0.0-beta.26"
  NOTES = "RELEASE_NOTES_V2_BETA26.md"
  PATCH_NOTES = "RELEASE_NOTES_V2_BETA26_1.md"

  def workflow
    YAML.safe_load(File.read("#{WORKFLOWS}/install-set.yml"))
  end

  def test_reviewed_checker
    file = File.join(__dir__, "check_install_set.rb")
    assert File.file?(file), "Missing #{file}"
    assert_equal "16f36753a99e5a1f77008ca83ef44a3c3af691ae705ac6af08bf826bea54cba2",
                 Digest::SHA256.file(file).hexdigest
  end

  def test_ci_runs_this_suite
    ci = YAML.safe_load(File.read("#{WORKFLOWS}/ci.yml"), aliases: true)
    job = ci.fetch("jobs").fetch("changes")
    refute job.key?("if")
    step = {"name" => "Test the install set check and its workflow",
            "run" => "ruby scripts/check_install_set_test.rb\nruby scripts/install_set_workflow_test.rb\n"}
    assert_equal 1, job.fetch("steps").count(step)
  end

  def test_complete_workflow
    shell = <<~'BASH'
      notes=$(ruby -ryaml -e '
        version = YAML.safe_load(File.read("shard.yml")).fetch("version")
        release = /\A2\.0\.0-(beta|rc)\.(\d+(?:\.\d+)?)\z/.match(version) if version.is_a?(String)
        unless release
          message = "Unsupported Amber release version: #{version}\n"
          File.open(ENV.fetch("GITHUB_STEP_SUMMARY"), "a") { |file| file.write(message) }
          STDERR.write(message)
          exit 1
        end
        puts "RELEASE_NOTES_V2_#{release[1].upcase}#{release[2].tr(".", "_")}.md"
      ')
      if [[ ! -f "$notes" ]]; then
        echo "Missing release notes: $notes" | tee -a "$GITHUB_STEP_SUMMARY" >&2
        exit 1
      fi
      IFS=' ' read -r -a entries <<< "$FOLLOWS"
      if [[ "$FOLLOWS" == *$'\n'* || ${#entries[@]} -gt 2 ]]; then
        echo "Expected up to two space-separated follows entries" | tee -a "$GITHUB_STEP_SUMMARY" >&2
        exit 2
      fi
      args=(--library amber --commit "$GITHUB_SHA" --notes "$notes")
      for entry in "${entries[@]}"; do
        args+=(--follows "$entry")
      done
      ruby scripts/check_install_set.rb "${args[@]}" >> "$GITHUB_STEP_SUMMARY" 2>&1
    BASH
    expected = {
      "name" => "Install set",
      "on" => {
        "push" => {"branches" => ["release/**"], "tags" => ["v2.*"]},
        "workflow_dispatch" => {"inputs" => {"follows" => {
          "description" => "One or two LIB=VERSION@SHA entries separated by a space",
          "type" => "string", "required" => false, "default" => ""
        }}}
      },
      "permissions" => {"contents" => "read"},
      "jobs" => {"install-set" => {
        "name" => "Installs beside the newest releases",
        "runs-on" => "ubuntu-24.04", "timeout-minutes" => 20,
        "steps" => [
          {"uses" => "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1", "with" => {"persist-credentials" => false}},
          {"name" => "Install verified crystal-alpha and Minecart", "run" => "bash scripts/install_archives.sh"},
          {"name" => "Check the install set", "shell" => "bash",
           "env" => {"GH_TOKEN" => "${{ github.token }}", "FOLLOWS" => "${{ inputs.follows }}"},
           "run" => shell}
        ]
      }}
    }
    assert_equal expected, workflow
  end

  def run_step(version: VERSION, files: [NOTES], directory: nil, follows: "", code: 0)
    shell = workflow.fetch("jobs").fetch("install-set").fetch("steps").last.fetch("run")
    Dir.mktmpdir("install set") do |dir|
      Dir.mkdir("#{dir}/scripts")
      File.write("#{dir}/shard.yml", "name: amber\nversion: #{version.to_json}\n")
      files.each { |name| File.write("#{dir}/#{name}", "Release notes\n") }
      Dir.mkdir("#{dir}/#{directory}") if directory
      File.write("#{dir}/scripts/check_install_set.rb", <<~'RUBY')
        require "json"
        File.write("argv", JSON.generate(ARGV))
        puts "# Install set report"
        exit Integer(ENV.fetch("CODE"))
      RUBY
      summary = "#{dir}/job summary"
      File.write(summary, "Earlier output\n")
      env = {"PATH" => "#{File.dirname(RbConfig.ruby)}:#{ENV.fetch('PATH')}", "GITHUB_SHA" => SHA,
             "GITHUB_STEP_SUMMARY" => summary, "FOLLOWS" => follows, "CODE" => code.to_s}
      output, status = Open3.capture2e(env, "bash", "--noprofile", "--norc", "-eo", "pipefail",
                                      "-c", shell, chdir: dir)
      refute File.exist?("#{dir}/injected")
      argv = File.read("#{dir}/argv") if File.exist?("#{dir}/argv")
      [status.exitstatus, output, File.read(summary), argv && JSON.parse(argv)]
    end
  end

  def test_arguments_status_and_summary
    cases = [[[], 0], [[GRANT], 1], [[OTHER, GRANT], 2], [[GRANT, OTHER], 0],
             [['$(touch${IFS}injected);*'], 2], [["*"], 2], [['a\b'], 2]]
    cases.each do |entries, code|
      args = ["--library", "amber", "--commit", SHA, "--notes", NOTES]
      entries.each { |entry| args.push("--follows", entry) }
      assert_equal [code, "", "Earlier output\n# Install set report\n", args],
                   run_step(follows: entries.join(" "), code: code)
    end
  end

  def test_patch_beta
    args = ["--library", "amber", "--commit", SHA, "--notes", PATCH_NOTES]
    assert_equal [0, "", "Earlier output\n# Install set report\n", args],
                 run_step(version: "2.0.0-beta.26.1", files: [NOTES, PATCH_NOTES])
  end

  def test_smallest_beta
    args = ["--library", "amber", "--commit", SHA, "--notes", "RELEASE_NOTES_V2_BETA0.md"]
    assert_equal [0, "", "Earlier output\n# Install set report\n", args],
                 run_step(version: "2.0.0-beta.0", files: ["RELEASE_NOTES_V2_BETA0.md"])
  end

  def test_release_candidates
    {"2.0.0-rc.0" => "RELEASE_NOTES_V2_RC0.md", "2.0.0-rc.1" => "RELEASE_NOTES_V2_RC1.md",
     "2.0.0-rc.1.1" => "RELEASE_NOTES_V2_RC1_1.md"}.each do |version, notes|
      args = ["--library", "amber", "--commit", SHA, "--notes", notes]
      assert_equal [0, "", "Earlier output\n# Install set report\n", args],
                   run_step(version: version, files: [NOTES, "RELEASE_NOTES_V2_BETA1.md", notes])
    end
  end

  def test_release_candidate_needs_its_own_notes
    message = "Missing release notes: RELEASE_NOTES_V2_RC1.md\n"
    assert_equal [1, message, "Earlier output\n#{message}", nil],
                 run_step(version: "2.0.0-rc.1", files: ["RELEASE_NOTES_V2_BETA1.md"])
  end

  def test_missing_notes_stops_before_the_checker
    message = "Missing release notes: #{PATCH_NOTES}\n"
    assert_equal [1, message, "Earlier output\n#{message}", nil],
                 run_step(version: "2.0.0-beta.26.1", files: [NOTES, "CHANGELOG.md"])
  end

  def test_directory_in_place_of_notes_stops_before_the_checker
    message = "Missing release notes: #{NOTES}\n"
    assert_equal [1, message, "Earlier output\n#{message}", nil], run_step(files: [], directory: NOTES)
  end

  def test_extra_or_multiline_entries_stop_before_the_checker
    message = "Expected up to two space-separated follows entries\n"
    ["#{GRANT} #{OTHER} extra", "#{GRANT}\n#{OTHER}"].each do |input|
      assert_equal [2, message, "Earlier output\n#{message}", nil], run_step(follows: input)
    end
  end

  def test_decoded_version_is_checked_before_shell_substitution
    ["2.0.0-rc.1\n", " 2.0.0-rc.1", "", nil, 2].each do |version|
      message = "Unsupported Amber release version: #{version}\n"
      assert_equal [1, message, "Earlier output\n#{message}", nil],
                   run_step(version: version, files: ["RELEASE_NOTES_V2_RC1.md"]), version.inspect
    end
  end

  def test_version_must_match_the_entire_prerelease_number
    %w[2.0.0-beta 2.0.0-beta.-1 x2.0.0-beta.26 2x0.0-beta.26 2.0x0-beta.26 2.0.0-betax26 2.0.0-beta.
       2.0.0-beta.26. 2.0.0-beta.26x1 2.0.0-beta.26.1.2 2.0.0-beta.26rc
       2.0.0-rc 2.0.0-rc.-1 2.0.0-rc.1. 2.0.0-rc.1.1.1 2.0.0-RC.1 2.0.0-alpha.1 2.0.0-betarc.1 2.0.0].each do |version|
      message = "Unsupported Amber release version: #{version}\n"
      assert_equal [1, message, "Earlier output\n#{message}", nil], run_step(version: version)
    end
  end
end
