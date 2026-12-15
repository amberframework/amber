# frozen_string_literal: true

require "minitest/autorun"
require "fileutils"
require "tmpdir"
require "yaml"
require "rbconfig"
require_relative "ci_changes"

class CiChangesTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  JOBS = YAML.safe_load(File.read(File.join(ROOT, ".github/workflows/ci.yml")), aliases: true).fetch("jobs")
  GROUPS = {
    "spec" => %w[test test-macos test-floor crystal-alpha],
    "linkage" => %w[linkage linkage-macos],
    "regex" => %w[regex-on-mica],
    "lock" => %w[lock-checksums],
    "macos" => %w[test-macos linkage-macos]
  }.freeze
  # Each compute job, in workflow order, and every group it needs.
  JOB_GROUPS = {
    "test" => %w[spec], "test-macos" => %w[spec macos], "test-floor" => %w[spec],
    "crystal-alpha" => %w[spec], "linkage" => %w[linkage], "linkage-macos" => %w[linkage macos],
    "regex-on-mica" => %w[regex], "lock-checksums" => %w[lock]
  }.freeze

  def enabled(*paths)
    CiChanges.select_for_paths(paths).select { |_, value| value }.keys
  end

  def test_amber_inputs_and_unions
    assert_equal [], enabled("docs/rfc-map.md", "docs/decisions/0014-ci.md", "CHANGELOG.md")
    assert_equal [], enabled("docs/brand/hero-light.svg")
    assert_equal %w[spec regex], enabled("spec/amber/amber_spec.cr")
    assert_equal %w[spec regex], enabled("spec/support/a.cr", "spec/fixtures/a.txt")
    assert_equal %w[spec linkage regex], enabled("src/amber/router/router.cr")
    assert_equal %w[spec linkage macos], enabled("scripts/linkage/minimal_json_app.cr")
    assert_equal %w[linkage macos], enabled("scripts/check_linkage.sh")
    assert_equal %w[regex], enabled("scripts/check_regex_on_mica.sh")
    assert_equal %w[lock], enabled("scripts/install_pinned_minecart.sh")
    assert_equal %w[spec regex lock], enabled("docs/rfc-map.md", "spec/a.cr", "scripts/install_pinned_minecart.sh")
    %w[unknown shard.yml shard.lock src/amber.cr .github/workflows/ci.yml scripts/ci_changes.rb
       spec-other/a.cr].each do |path|
      assert_equal GROUPS.keys, enabled("docs/rfc-map.md", path), path
    end
    %w[docs/contributing/review_rules.yml docs/unknown.cr].each do |path|
      assert_equal GROUPS.keys - %w[macos], enabled("docs/rfc-map.md", path), path
    end
  end

  # Paths with no platform code select no macOS, whatever else they select.
  def test_documentation_and_contributor_programs_select_no_macos
    everything_but_macos = GROUPS.keys - %w[macos]
    {
      "docs/contributing/review_rules.yml" => everything_but_macos,
      "docs/plans/notes.txt" => everything_but_macos,
      "docs/examples/bridge.c" => everything_but_macos,
      ".github/CONTRIBUTING.md" => everything_but_macos,
      ".github/pull_request_template.md" => everything_but_macos,
      ".claude/skills/take-work/SKILL.md" => everything_but_macos,
      "RELEASE_NOTES_V2_BETA23.md" => everything_but_macos,
      "RELEASE_NOTES_V2_BETA23.txt" => everything_but_macos,
      "scripts/contributing/check_issue_is_linked.cr" => everything_but_macos,
      "scripts/contributing/bin/check_cited_lines.cr" => everything_but_macos
    }.each { |path, expected| assert_equal expected, enabled(path), path }
    assert_equal everything_but_macos, enabled("docs/rfc-map.md", ".github/CONTRIBUTING.md", "RELEASE_NOTES_V2_BETA23.md")
    # One step outside each prefix still runs macOS.
    %w[doc/a.txt docs.txt scripts/contributing.cr scripts/contributor/a.cr RELEASE_NOTES
       release_notes_v2.txt a.mdx .github/workflows/ci.yml].each do |path|
      assert_includes enabled(path), "macos", path
    end
    assert_equal GROUPS.keys, enabled(".github/workflows/ci.yml", "docs/rfc-map.md", "scripts/contributing/a.cr")
  end

  def test_contributor_program_with_libc_selects_no_macos
    fixture do |base|
      FileUtils.mkdir_p(@dir + "/scripts/contributing")
      File.write(@dir + "/scripts/contributing/pid.cr", "PID = LibC.getpid\n")
      head = commit
      assert_equal GROUPS.keys - %w[macos], cli(event(base, head, head))
      File.write(@dir + "/docs/guide.md", "docs only\n")
      docs = commit
      assert_equal [], cli(event(head, docs, docs))
      FileUtils.mkdir_p(@dir + "/.github/workflows")
      File.write(@dir + "/.github/workflows/ci.yml", "on: push\n")
      workflow = commit
      assert_equal GROUPS.keys, cli(event(docs, workflow, workflow))
    end
  end

  def test_documentation_read_by_the_beta_contract_and_crystal_specs
    sources = %w[scripts/check_beta_contract.sh spec/amber/docs/guide_examples_spec.cr
                 spec/amber/readme_version_spec.cr]
    inputs = sources.flat_map do |path|
      File.read(File.join(ROOT, path)).scan(%r{[\w./-]+\.md\b})
    end.uniq
    assert_includes inputs, "README.md"
    assert_includes inputs, "docs/guides/schema-api.md"
    inputs.each { |path| assert_includes enabled(path), "spec", path }
  end

  def test_tracked_inputs_keep_their_consumers
    files, status = Open3.capture2("git", "-C", ROOT, "ls-files", "-z")
    assert status.success?
    paths = files.split("\0")
    assert_includes paths, "spec/amber/amber_spec.cr"
    paths.each do |path|
      groups = enabled(path)
      assert_includes groups, "spec", path if path.start_with?("src/", "spec/")
      assert_includes groups, "regex", path if path.start_with?("src/", "spec/")
      assert_includes groups, "linkage", path if path.start_with?("src/", "scripts/linkage/")
      assert_equal GROUPS.keys, groups, path if path.start_with?(".github/workflows/")
    end
  end

  def refuses(message, &block)
    error = assert_raises(CiChanges::InputError, &block)
    assert_equal message, error.message
  end

  def test_path_count_boundaries
    assert_equal [], enabled("docs/a.md")
    assert_equal [], enabled(*Array.new(10_000, "docs/a.md"))
    refuses("expected at least 1 changed path, got 0") { enabled }
    refuses("changed path count 10001 exceeds maximum 10000") { enabled(*Array.new(10_001, "docs/a.md")) }
  end

  def test_repository_relative_path_boundaries
    assert_equal GROUPS.keys, enabled("a")
    refuses("changed path must be a String, got NilClass") { enabled(nil) }
    refuses("changed path must not be empty") { enabled("") }
    refuses("changed path must not contain NUL bytes") { enabled("docs/a\0.md") }
    %w[/docs/a.md docs/../a.md docs/./a.md docs//a.md docs/a.md/].each do |path|
      refuses("changed path must stay inside the repository: #{path.inspect}") { enabled(path) }
    end
  end

  def test_sha_syntax_is_checked_before_git
    ["0" * 40, "f" * 40].each { |sha| assert_match CiChanges::COMMIT_SHA, sha }
    [nil, "", "a" * 39, "a" * 41, "A" * 40, "g" * 40].each do |sha|
      3.times do |index|
        arguments = Array.new(3, "a" * 40)
        arguments[index] = sha
        refuses("expected a 40-character lowercase hex commit SHA") do
          CiChanges.changed_paths_from_git(ROOT, *arguments)
        end
      end
    end
  end

  def test_complete_requires_exact_keys_and_booleans
    docs = CiChanges.select_for_paths(["docs/a.md"])
    assert_equal "spec=false\nlinkage=false\nregex=false\nlock=false\nmacos=false\ncomplete=true",
                 CiChanges.format_github_output(docs)
    GROUPS.each_key do |key|
      [nil, 0, "", "false", "true"].each do |value|
        refuses("#{key} must be true or false") { CiChanges.format_github_output(docs.merge(key => value)) }
      end
      incomplete = docs.reject { |k, _| k == key }
      [incomplete, docs.merge("extra" => true), nil].each do |bad|
        refuses("expected exactly spec, linkage, regex, lock, macos") { CiChanges.format_github_output(bad) }
      end
    end
  end

  def git(*arguments)
    output, error, status = Open3.capture3("git", "-C", @dir, *arguments)
    assert status.success?, error
    output.strip
  end

  def commit
    git("add", "--all")
    git("commit", "-qm", "Test path selection")
    git("rev-parse", "HEAD")
  end

  def fixture
    Dir.mktmpdir do |dir|
      @dir = dir
      git("init", "-q")
      git("config", "user.name", "AgentC")
      git("config", "user.email", "agent_c@agentc.consulting")
      git("config", "diff.renames", "true")
      %w[scripts docs src spec].each { |name| FileUtils.mkdir_p(File.join(dir, name)) }
      FileUtils.cp(File.join(__dir__, "ci_changes.rb"), File.join(dir, "scripts"))
      File.write(dir + "/docs/guide.md", (1..30).to_a.join("\n") + "\n")
      File.write(dir + "/src/amber.cr", "source\n")
      yield commit
    end
  end

  # The workflow fetches the base branch's current tip into
  # refs/remotes/origin/v2-dev; the selector diffs from it. Side effect:
  # this moves that ref in the fixture repository to `base`.
  def event(base, head, merge)
    git("update-ref", "refs/remotes/origin/v2-dev", base)
    {"EVENT_NAME" => "pull_request", "BASE_REF" => "v2-dev", "HEAD_REF" => "topic",
     "BASE_REPO" => "amberframework/amber", "HEAD_REPO" => "amberframework/amber",
     "HEAD_SHA" => head, "MERGE_SHA" => merge}
  end

  def cli(env)
    out, err, status = Open3.capture3(env, RbConfig.ruby, @dir + "/scripts/ci_changes.rb", "github-output")
    assert status.success?, err
    fields = out.lines.map { |line| line.chomp.split("=", 2) }.to_h
    assert_equal GROUPS.keys + ["complete"], fields.keys
    assert_equal "true", fields.delete("complete")
    fields.select { |_, value| value == "true" }.keys
  end

  def test_rename_in_either_direction_includes_deletions_and_unusual_names
    fixture do |base|
      # The destination alone must be skippable or the test cannot catch
      # Git hiding the deleted source path through rename detection.
      assert_empty enabled("docs/moved.md")
      git("mv", "src/amber.cr", "docs/moved.md")
      head = commit
      assert_equal GROUPS.keys, cli(event(base, head, head))
      assert_equal ["docs/moved.md", "src/amber.cr"], CiChanges.changed_paths_from_git(@dir, base, head, head)
      git("mv", "docs/moved.md", "src/amber.cr")
      tip = commit
      assert_equal GROUPS.keys, cli(event(head, tip, tip))
      unusual = "spec/file with\na newline.cr"
      File.write(File.join(@dir, unusual), "fixture")
      last = commit
      assert_equal [unusual], CiChanges.changed_paths_from_git(@dir, tip, last, last)
      assert_equal %w[spec regex], cli(event(tip, last, last))
    end
  end

  def test_divergent_upstream_rename_selects_merged_destination
    fixture do |fork|
      git("mv", "docs/guide.md", "spec/promoted.cr")
      git("mv", "src/amber.cr", "src/unrelated.cr")
      base = commit
      git("checkout", "-qb", "topic", fork)
      File.open(@dir + "/docs/guide.md", "a") { |file| file.puts "topic" }
      head = commit
      git("checkout", "-qb", "merge", base)
      git("merge", "-q", "--no-edit", head)
      merge = git("rev-parse", "HEAD")
      assert_equal ["docs/guide.md", "spec/promoted.cr"], CiChanges.changed_paths_from_git(@dir, base, head, merge)
      assert_equal %w[spec regex], cli(event(base, head, merge))
      assert_equal GROUPS.keys, cli(event(base, head, nil))
    end
  end

  def test_nonempty_diff_is_required_for_each_valid_sha_and_only_regular_prs_filter
    fixture do |base|
      File.write(@dir + "/docs/a.md", "a")
      tip = commit
      good = event(base, tip, tip)
      assert_equal [], cli(good)
      %w[BASE_REPO HEAD_REPO].each do |field|
        [nil, "", "fork/amber"].each do |repo|
          assert_equal GROUPS.keys, cli(good.merge(field => repo)), "#{field}=#{repo.inspect}"
        end
      end
      %w[HEAD_SHA MERGE_SHA].each do |field|
        [nil, "", "0" * 39, "f" * 41, "A" * 40, "z" * 40, "0" * 40, "f" * 40].each do |sha|
          assert_equal GROUPS.keys, cli(good.merge(field => sha)), "#{field}=#{sha.inspect}"
        end
      end
      assert_equal GROUPS.keys, cli(event(base, base, tip))
      assert_equal GROUPS.keys, cli(event(base, tip, base))
      assert_equal GROUPS.keys, cli(event(base, base, base))
      {"EVENT_NAME" => [nil, "", "push", "workflow_dispatch", "release", "merge_group"],
       "HEAD_REF" => [nil, "", "release/v2", "release-beta", "main", "v2-dev", "master"],
       "BASE_REF" => [nil, "", "main", "master", "release/v2"]}.each do |key, values|
        values.each { |value| assert_equal GROUPS.keys, cli(good.merge(key => value)) }
      end
      assert_equal [], cli(good.merge("HEAD_REF" => "releases"))
    end
  end

  # pull_request.base.sha is the base as of the last push. After v2-dev
  # gains a workflow change, a reopen (new merge commit, old BASE_SHA) and a
  # rerun (old merge commit, v2-dev moved again) still judge only the PR.
  def test_stale_base_sha_is_ignored_on_reopen_and_rerun
    fixture do |_base|
      FileUtils.mkdir_p(@dir + "/src/amber")
      File.write(@dir + "/src/amber/darwin.cr", "{% if flag?(:darwin) %}\nX = 1\n{% end %}\n")
      stale = commit
      git("checkout", "-qb", "v2-dev", stale)
      FileUtils.mkdir_p(@dir + "/.github/workflows")
      File.write(@dir + "/.github/workflows/ci.yml", "on: push\n")
      File.write(@dir + "/src/amber/darwin.cr", "{% if flag?(:darwin) %}\nX = 2\n{% end %}\n")
      tip = commit
      cases = {
        "spec only" => [-> { File.write(@dir + "/spec/a_spec.cr", "it \"a\" { }\n") }, %w[spec regex]],
        "docs only" => [-> { File.write(@dir + "/docs/new.md", "new\n") }, []],
        "platform code" => [-> { File.write(@dir + "/src/amber/unix.cr", "{% if flag?(:unix) %}\n{% end %}\n") },
                            %w[spec linkage regex macos]]
      }
      cases.each do |name, (change, expected)|
        git("checkout", "-q", "-B", "topic", stale)
        change.call
        head = commit
        git("checkout", "-q", "-B", "merge", tip)
        git("merge", "-q", "--no-edit", head)
        merge = git("rev-parse", "HEAD")
        assert_equal expected, cli(event(tip, head, merge).merge("BASE_SHA" => stale)), "reopen: #{name}"
        git("checkout", "-q", "v2-dev")
        File.write(@dir + "/.github/workflows/ci.yml", "on: [push, #{name.tr(' ', '_')}]\n")
        later = commit
        assert_equal expected, cli(event(later, head, merge).merge("BASE_SHA" => stale)), "rerun: #{name}"
        git("reset", "-q", "--hard", tip)
      end
      # Without the fetched tip, the same docs-only PR runs every group.
      git("checkout", "-q", "-B", "topic", stale)
      File.write(@dir + "/docs/new.md", "new\n")
      head = commit
      docs_only = event(tip, head, head)
      assert_equal [], cli(docs_only)
      git("update-ref", "-d", "refs/remotes/origin/v2-dev")
      assert_equal GROUPS.keys, cli(docs_only)
      _, err, = Open3.capture3(docs_only, RbConfig.ruby, @dir + "/scripts/ci_changes.rb", "github-output")
      assert_equal "ci_changes.rb: falling back to all groups (base branch tip unavailable: origin/v2-dev)\n", err
    end
  end

  # Check the complete expression, including operators and grouping, before
  # using the same truth table for a missing, malformed or failed selection.
  def scheduled(outputs, result: "success", canceled: false)
    groups = GROUPS.keys
    checks = groups.map do |group|
      "(steps.select.outputs.#{group} == 'true' || steps.select.outputs.#{group} == 'false')"
    end
    tokens = groups.map { |group| "steps.select.outputs.#{group} == 'false' && '|#{group}|' || ''" }
    slots = groups.each_index.map { |index| "{#{index}}" }.join
    expected = "${{ steps.select.outputs.complete == 'true' && #{checks.join(' && ')} && " \
               "format('#{slots}', #{tokens.join(', ')}) || '' }}"
    actual = JOBS.fetch("changes").fetch("outputs").fetch("skip")
    assert_equal expected, actual.split.join(" ")
    valid = outputs["complete"] == "true" && groups.all? { |group| %w[true false].include?(outputs[group]) }
    skip = valid ? groups.select { |group| outputs[group] == "false" } : []

    JOB_GROUPS.select do |id, needed|
      job = JOBS.fetch(id)
      assert_equal "changes", job["needs"]
      selected = needed.map { |group| "!contains(needs.changes.outputs.skip, '|#{group}|')" }.join(" && ")
      assert_equal "${{ !cancelled() && (needs.changes.result != 'success' || #{selected}) }}", job["if"]
      !canceled && (result != "success" || needed.none? { |group| skip.include?(group) })
    end.keys
  end

  def test_failed_selection_and_each_missing_or_invalid_field_run_every_job
    all = JOB_GROUPS.keys
    docs = GROUPS.keys.to_h { |group| [group, "false"] }.merge("complete" => "true")
    assert_empty scheduled(docs)
    assert_equal %w[test test-floor crystal-alpha regex-on-mica],
                 scheduled(docs.merge("spec" => "true", "regex" => "true"))
    assert_equal %w[test test-macos test-floor crystal-alpha],
                 scheduled(docs.merge("spec" => "true", "macos" => "true"))
    assert_equal %w[linkage linkage-macos], scheduled(docs.merge("linkage" => "true", "macos" => "true"))
    assert_empty scheduled(docs.merge("macos" => "true"))
    assert_equal all, scheduled({}, result: "failure")
    assert_equal all, scheduled(docs, result: "failure")
    assert_equal all, scheduled(docs, result: "skipped")
    assert_equal all, scheduled({})
    assert_equal all, scheduled({"spec" => "false", "complete" => "true"})
    assert_empty scheduled({}, result: "failure", canceled: true)
    docs.each_key do |key|
      assert_equal all, scheduled(docs.reject { |name, _| name == key })
      ["", "invalid", "0"].each { |bad| assert_equal all, scheduled(docs.merge(key => bad)) }
    end
    assert_equal all, scheduled(docs.merge("complete" => "false"))
  end

  def test_every_compute_check_keeps_its_name_and_selector_inputs
    linkage = "No PCRE2, no OpenSSL with -Dwithout_openssl, no libz with -Dwithout_zlib, on Crystal 1.22.2 on"
    names = ["Crystal 1.22.1 on ubuntu-24.04", "Crystal 1.22.1 on macos-15",
             "Crystal 1.20.0 on ubuntu-24.04", "crystal-alpha 1.22.3-incremental-11 on ubuntu-24.04",
             "#{linkage} ubuntu-24.04", "#{linkage} macos-15", "Every regex runs on Mica",
             "shard.lock checksums verified by Minecart"]
    assert_equal JOB_GROUPS.keys.sort, (JOBS.keys - %w[changes macos]).sort
    assert_equal names, JOB_GROUPS.keys.map { |id| JOBS.fetch(id).fetch("name") }
    steps = JOBS.fetch("changes").fetch("steps")
    assert_equal 0, steps.first.dig("with", "fetch-depth")
    assert_equal false, steps.first.dig("with", "persist-credentials")
    assert_equal 'git config --global --add safe.directory "$GITHUB_WORKSPACE"', steps.fetch(1)["run"]
    fetch = steps.fetch(-2)
    assert_equal "Fetch the current base branch tip", fetch["name"]
    assert_equal "${{ github.event_name == 'pull_request' }}", fetch["if"]
    assert_equal({"BASE_REF" => "${{ github.base_ref }}"}, fetch["env"])
    assert_equal 'git fetch --no-tags --filter=blob:none origin ' \
                 '"+refs/heads/${BASE_REF}:refs/remotes/origin/${BASE_REF}"', fetch["run"]
    assert_equal "select", steps.last["id"]
    assert_equal 'ruby scripts/ci_changes.rb github-output >> "$GITHUB_OUTPUT"', steps.last["run"]
    assert_equal({"EVENT_NAME" => "${{ github.event_name }}", "BASE_REF" => "${{ github.base_ref }}",
                  "REF" => "${{ github.ref }}", "BASE_REPO" => "${{ github.repository }}",
                  "HEAD_REPO" => "${{ github.event.pull_request.head.repo.full_name }}",
                  "HEAD_REF" => "${{ github.head_ref }}",
                  "HEAD_SHA" => "${{ github.event.pull_request.head.sha }}", "MERGE_SHA" => "${{ github.sha }}"},
                 steps.last["env"])
    JOBS.each_value do |job|
      job.fetch("steps").each do |step|
        assert_match(/@[a-f0-9]{40}\z/, step["uses"]) if step["uses"]
      end
    end
  end

  def test_macos_paths_by_name
    assert_equal %w[spec regex macos], enabled("spec/support/darwin_listen_backlog.c")
    assert_equal %w[spec regex macos], enabled("spec/support/shim.h")
    assert_equal %w[linkage macos], enabled("scripts/check_linkage.sh")
    assert_equal %w[spec linkage macos], enabled("scripts/linkage/minimal_json_app.cr")
    assert_equal %w[spec linkage regex macos], enabled("src/amber/server/bridge.m")
    refute_includes enabled("spec/amber/amber_spec.cr"), "macos"
    refute_includes enabled("src/amber/router/router.cr"), "macos"
    refute_includes enabled("docs/macos.md"), "macos"
    assert_includes enabled("docs/rfc-map.md", "shard.lock"), "macos"
  end

  def test_tracked_platform_files_select_macos
    # Read from Git: the selector job checks out only part of the tree.
    holds = lambda do |path|
      source, status = Open3.capture2("git", "-C", ROOT, "cat-file", "-p", "HEAD:#{path}")
      assert status.success?, path
      source.scrub.match?(CiChanges::PLATFORM_CODE)
    end
    %w[src/amber/server/raise_open_file_limit.cr src/amber/server/request_slot_lease.cr
       src/amber/configuration/credentials_directory.cr spec/support/listen_backlog_reader.cr].each do |path|
      assert holds.call(path), path
    end
    refute holds.call("src/amber/router/router.cr")
  end

  def test_platform_code_in_a_changed_crystal_file_selects_macos
    fixture do |base|
      FileUtils.mkdir_p(@dir + "/src/amber")
      File.write(@dir + "/src/amber/darwin.cr", "{% if flag?(:darwin) %}\nX = 1\n{% end %}\n")
      File.write(@dir + "/src/amber/plain.cr", "module Plain\nend\n")
      start = commit
      cases = {
        "plain source" => [-> { File.write(@dir + "/src/amber/plain.cr", "module Plain\n  Y = 2\nend\n") }, %w[spec linkage regex]],
        "file holding flag?(:darwin)" => [-> { File.write(@dir + "/src/amber/darwin.cr", "{% if flag?(:darwin) %}\nX = 2\n{% end %}\n") }, %w[spec linkage regex macos]],
        "flag?(:unix) added" => [-> { File.write(@dir + "/src/amber/plain.cr", "{% if flag?(:unix) %}\n{% end %}\n") }, %w[spec linkage regex macos]],
        "flag?(:arm64) added" => [-> { File.write(@dir + "/src/amber/plain.cr", "{% if flag?(:arm64) %}\n{% end %}\n") }, %w[spec linkage regex macos]],
        "flag?(:armhf) added" => [-> { File.write(@dir + "/src/amber/plain.cr", "{% if flag?(:armhf) %}\n{% end %}\n") }, %w[spec linkage regex macos]],
        "LibC call added" => [-> { File.write(@dir + "/src/amber/plain.cr", "module Plain\n  PID = LibC.getpid\nend\n") }, %w[spec linkage regex macos]],
        "top-level fun added" => [-> { File.write(@dir + "/src/amber/callback.cr", "fun amber_callback(value : Int32) : Int32\n  value\nend\n") }, %w[spec linkage regex macos]],
        "lib binding added" => [-> { File.write(@dir + "/src/amber/binding.cr", "lib LibFoo\n  fun foo : Int32\nend\n") }, %w[spec linkage regex macos]],
        "@[Link] added" => [-> { File.write(@dir + "/src/amber/linked.cr", "@[Link(\"z\")]\nlib LibZ\nend\n") }, %w[spec linkage regex macos]],
        "platform file deleted" => [-> { File.delete(@dir + "/src/amber/darwin.cr") }, %w[spec linkage regex macos]],
        "flag?(:release) added" => [-> { File.write(@dir + "/src/amber/plain.cr", "{% if flag?(:release) %}\n{% end %}\n") }, %w[spec linkage regex]],
        "spec only" => [-> { File.write(@dir + "/spec/a_spec.cr", "it \"a\" { }\n") }, %w[spec regex]],
        "docs only" => [-> { File.write(@dir + "/docs/new.md", "new\n") }, []]
      }
      cases.each do |name, (change, expected)|
        git("checkout", "-q", "-B", "case", start)
        change.call
        head = commit
        assert_equal expected, cli(event(start, head, head)), name
      end
      # Adding the platform file itself selects macOS.
      assert_equal %w[spec linkage regex macos], cli(event(base, start, start))
    end
  end

  def test_macos_runs_at_release_time_and_skips_v2_dev_pushes
    fixture do |_base|
      everything_but_macos = GROUPS.keys - %w[macos]
      assert_equal everything_but_macos, cli({"EVENT_NAME" => "push", "REF" => "refs/heads/v2-dev"})
      [{"EVENT_NAME" => "push", "REF" => "refs/tags/v2.0.0"},
       {"EVENT_NAME" => "push", "REF" => "refs/heads/release/v2.0"},
       {"EVENT_NAME" => "push", "REF" => "refs/heads/v2-dev-other"},
       {"EVENT_NAME" => "push"},
       {"EVENT_NAME" => "workflow_dispatch", "REF" => "refs/heads/v2-dev"}].each do |env|
        assert_equal GROUPS.keys, cli(env), env.inspect
      end
    end
  end

  def test_macos_check_resolves_when_its_jobs_are_skipped
    gate = JOBS.fetch("macos")
    assert_equal "macOS", gate.fetch("name")
    assert_equal %w[changes test-macos linkage-macos], gate.fetch("needs")
    assert_equal "${{ always() }}", gate.fetch("if")
    assert_equal "${{ join(needs.*.result, ' ') }}", gate.fetch("steps").first.dig("env", "RESULTS")
    script = gate.fetch("steps").first.fetch("run")
    run = lambda do |results|
      _, _, status = Open3.capture3({"RESULTS" => results}, "sh", "-c", script)
      status.success?
    end
    assert run.call("success skipped skipped")
    assert run.call("success success success")
    %w[failure cancelled].each { |bad| refute run.call("success #{bad} skipped"), bad }
    refute run.call("failure skipped skipped")
    on = YAML.safe_load(File.read(File.join(ROOT, ".github/workflows/ci.yml")), aliases: true).fetch(true)
    assert_equal %w[v2-dev release/**], on.dig("push", "branches")
    assert_equal %w[v2.*], on.dig("push", "tags")
    assert on.key?("workflow_dispatch")
  end
end

