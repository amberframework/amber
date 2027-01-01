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
    "spec" => %w[test test-macos test-floor crystal-alpha windows-uploads],
    "linkage" => %w[linkage linkage-macos],
    "regex" => %w[regex-on-mica],
    "lock" => %w[lock-checksums],
    "floor" => %w[floor-build],
    "macos" => %w[test-macos linkage-macos]
  }.freeze
  # What a pull request or a non-release push can select (decision 0040).
  WITHOUT_MACOS = (GROUPS.keys - %w[macos]).freeze
  # The macOS jobs' own event condition, so a failed selection cannot run them.
  RELEASE_EVENT = "(github.event_name == 'workflow_dispatch' || startsWith(github.ref, 'refs/tags/') || " \
                  "startsWith(github.ref, 'refs/heads/release/'))"
  # Jobs a pull request never runs, so the org's shared Linux runners go to
  # the split spec jobs (decision 0042). Pushes and releases run them.
  PUSH_ONLY = %w[test-floor linkage].freeze
  NOT_A_PULL_REQUEST = "github.event_name != 'pull_request' && "
  # The floor release's build of the library runs on pull requests only;
  # pushes run the full floor suite instead (decision 0062).
  PULL_REQUEST_ONLY = %w[floor-build].freeze
  ONLY_A_PULL_REQUEST = "github.event_name == 'pull_request' && "
  # Each compute job, in workflow order, and every group it needs.
  JOB_GROUPS = {
    "test" => %w[spec], "test-macos" => %w[spec macos], "test-floor" => %w[spec],
    "floor-build" => %w[floor], "crystal-alpha" => %w[spec], "linkage" => %w[linkage], "linkage-macos" => %w[linkage macos],
    "regex-on-mica" => %w[regex], "lock-checksums" => %w[lock], "windows-uploads" => %w[spec]
  }.freeze

  def enabled(*paths)
    CiChanges.select_for_paths(paths).select { |_, value| value }.keys
  end

  def test_amber_inputs_and_unions
    assert_equal [], enabled("docs/rfc-map.md", "docs/decisions/0014-ci.md", "CHANGELOG.md")
    assert_equal [], enabled("docs/brand/hero-light.svg")
    assert_equal %w[spec regex], enabled("spec/amber/amber_spec.cr")
    assert_equal %w[spec regex], enabled("spec/support/a.cr", "spec/fixtures/a.txt")
    assert_equal %w[spec linkage regex floor], enabled("src/amber/router/router.cr")
    assert_equal %w[spec linkage floor], enabled("scripts/linkage/minimal_json_app.cr")
    assert_equal %w[linkage], enabled("scripts/check_linkage.sh")
    assert_equal %w[regex], enabled("scripts/check_regex_on_mica.sh")
    assert_equal %w[lock], enabled("scripts/install_pinned_minecart.sh")
    assert_equal %w[spec regex lock], enabled("docs/rfc-map.md", "spec/a.cr", "scripts/install_pinned_minecart.sh")
    %w[unknown shard.yml shard.lock src/amber.cr .github/workflows/ci.yml scripts/ci_changes.rb
       spec-other/a.cr].each do |path|
      assert_equal GROUPS.keys - %w[macos], enabled("docs/rfc-map.md", path), path
    end
    assert_equal GROUPS.keys - %w[macos], enabled("docs/rfc-map.md", "docs/contributing/review_rules.yml")
  end

  # No path selects macOS: platform code, C and Swift sources, the linkage
  # programs and unclassified paths keep their other groups (decision 0040).
  def test_no_path_selects_macos
    {
      "spec/support/darwin_listen_backlog.c" => %w[spec regex],
      "src/amber/server/bridge.m" => %w[spec linkage regex floor],
      "src/amber/server/raise_open_file_limit.cr" => %w[spec linkage regex floor],
      "scripts/check_linkage.sh" => %w[linkage],
      "scripts/contributing/check_issue_is_linked.cr" => GROUPS.keys - %w[macos],
      ".github/workflows/ci.yml" => GROUPS.keys - %w[macos],
      "shard.lock" => GROUPS.keys - %w[macos],
      "docs/rfc-map.md" => [],
      "spec/support/shim.h" => %w[spec regex],
      # Markdown and release notes outside docs/ hold no platform code but
      # still run every Linux group.
      ".github/CONTRIBUTING.md" => WITHOUT_MACOS,
      ".github/pull_request_template.md" => WITHOUT_MACOS,
      ".claude/skills/take-work/SKILL.md" => WITHOUT_MACOS,
      "RELEASE_NOTES_V2_BETA23.md" => WITHOUT_MACOS,
      "RELEASE_NOTES_V2_BETA23.txt" => WITHOUT_MACOS,
      "docs/plans/notes.txt" => WITHOUT_MACOS,
      "docs/contributing/review_rules.yml" => WITHOUT_MACOS
    }.each { |path, expected| assert_equal expected, enabled(path), path }
  end

  def test_platform_code_in_a_pull_request_selects_no_macos
    fixture do |base|
      FileUtils.mkdir_p(@dir + "/src/amber")
      File.write(@dir + "/src/amber/darwin.cr", "{% if flag?(:darwin) %}\nX = 1\n{% end %}\n")
      File.write(@dir + "/src/amber/binding.cr", "lib LibFoo\n  fun foo : Int32\nend\n")
      head = commit
      assert_equal %w[spec linkage regex floor], cli(event(base, head, head))
      FileUtils.mkdir_p(@dir + "/.github/workflows")
      File.write(@dir + "/.github/workflows/ci.yml", "on: push\n")
      workflow = commit
      pr = event(head, workflow, workflow)
      assert_equal GROUPS.keys - %w[macos], cli(pr)
      # A fork, a release-named head and a failed selection run every other group.
      assert_equal GROUPS.keys - %w[macos], cli(pr.merge("HEAD_REPO" => "fork/amber"))
      assert_equal GROUPS.keys - %w[macos], cli(pr.merge("HEAD_REF" => "release/v2"))
      assert_equal GROUPS.keys - %w[macos], cli(pr.merge("HEAD_SHA" => "0" * 39))
    end
  end

  def test_guide_paths_select_checks_without_a_list_entry
    assert_equal %w[spec], enabled("docs/guides/security.md")
    assert_equal %w[spec regex], enabled("spec/amber/docs/cookies_guide_spec.cr")
    assert_equal [], enabled("docs/guides/sub/x.md")
    assert_equal [], enabled("docs/decisions/0001-x.md")
    assert_equal [], enabled("docs/guides.md")
  end

  # Snapshot before guide selection switched to a pattern (#2322).
  def test_every_original_spec_input_still_selects_specs
    %w[
      README.md docs/README.md docs/beta-installation.md docs/getting-started.md
      docs/migration-guide.md RELEASE_NOTES_V2_BETA8.md
      docs/guides/configuration.md docs/guides/action-helpers.md
      docs/guides/http1.md docs/guides/performance.md docs/guides/schema-api.md
      docs/guides/websockets.md
      scripts/check_beta_contract.sh scripts/install_pinned_iproute2.sh
    ].each { |path| assert_equal %w[spec], enabled(path), path }
  end

  def test_documentation_read_by_the_beta_contract_and_crystal_specs
    sources = %w[scripts/check_beta_contract.sh spec/amber/docs/guide_examples_spec.cr
                 spec/amber/readme_version_spec.cr]
    sources.concat(Dir.glob("spec/amber/docs/*_guide_spec.cr", base: ROOT))
    inputs = sources.flat_map do |path|
      File.read(File.join(ROOT, path)).scan(%r{[\w./-]+\.md\b})
    end.uniq
    assert_includes inputs, "README.md"
    assert_includes inputs, "docs/guides/http1.md"
    assert_includes inputs, "docs/guides/websockets.md"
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
      assert_includes groups, "floor", path if path.start_with?("src/", "scripts/linkage/")
      assert_equal WITHOUT_MACOS, groups, path if path.start_with?(".github/workflows/")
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
    assert_equal WITHOUT_MACOS, enabled("a")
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
    assert_equal "spec=false\nlinkage=false\nregex=false\nlock=false\nfloor=false\nmacos=false\ncomplete=true",
                 CiChanges.format_github_output(docs)
    GROUPS.each_key do |key|
      [nil, 0, "", "false", "true"].each do |value|
        refuses("#{key} must be true or false") { CiChanges.format_github_output(docs.merge(key => value)) }
      end
      incomplete = docs.reject { |k, _| k == key }
      [incomplete, docs.merge("extra" => true), nil].each do |bad|
        refuses("expected exactly spec, linkage, regex, lock, floor, macos") { CiChanges.format_github_output(bad) }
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
      assert_equal WITHOUT_MACOS, cli(event(base, head, head))
      assert_equal ["docs/moved.md", "src/amber.cr"], CiChanges.changed_paths_from_git(@dir, base, head, head)
      git("mv", "docs/moved.md", "src/amber.cr")
      tip = commit
      assert_equal WITHOUT_MACOS, cli(event(head, tip, tip))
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
      assert_equal WITHOUT_MACOS, cli(event(base, head, nil))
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
          assert_equal WITHOUT_MACOS, cli(good.merge(field => repo)), "#{field}=#{repo.inspect}"
        end
      end
      %w[HEAD_SHA MERGE_SHA].each do |field|
        [nil, "", "0" * 39, "f" * 41, "A" * 40, "z" * 40, "0" * 40, "f" * 40].each do |sha|
          assert_equal WITHOUT_MACOS, cli(good.merge(field => sha)), "#{field}=#{sha.inspect}"
        end
      end
      assert_equal WITHOUT_MACOS, cli(event(base, base, tip))
      assert_equal WITHOUT_MACOS, cli(event(base, tip, base))
      assert_equal WITHOUT_MACOS, cli(event(base, base, base))
      {"EVENT_NAME" => [nil, "", "push", "workflow_dispatch", "release", "merge_group"],
       "HEAD_REF" => [nil, "", "release/v2", "release-beta", "main", "v2-dev", "master"],
       "BASE_REF" => [nil, "", "main", "master", "release/v2"]}.each do |key, values|
        values.each do |value|
          expected = value == "workflow_dispatch" ? GROUPS.keys : WITHOUT_MACOS
          assert_equal expected, cli(good.merge(key => value)), "#{key}=#{value.inspect}"
        end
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
                            %w[spec linkage regex floor]]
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
      # Without the fetched tip, the same docs-only PR runs every group but macOS.
      git("checkout", "-q", "-B", "topic", stale)
      File.write(@dir + "/docs/new.md", "new\n")
      head = commit
      docs_only = event(tip, head, head)
      assert_equal [], cli(docs_only)
      git("update-ref", "-d", "refs/remotes/origin/v2-dev")
      assert_equal WITHOUT_MACOS, cli(docs_only)
      _, err, = Open3.capture3(docs_only, RbConfig.ruby, @dir + "/scripts/ci_changes.rb", "github-output")
      assert_equal "ci_changes.rb: falling back to every path group (base branch tip unavailable: origin/v2-dev)\n", err
    end
  end

  # Check the complete expression, including operators and grouping, before
  # using the same truth table for a missing, malformed or failed selection.
  def scheduled(outputs, result: "success", canceled: false, event: "push", ref: "refs/tags/v2.0.0")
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
      macos = needed.include?("macos")
      guard = macos ? "#{RELEASE_EVENT} && " : ""
      guard = NOT_A_PULL_REQUEST if PUSH_ONLY.include?(id)
      guard = ONLY_A_PULL_REQUEST if PULL_REQUEST_ONLY.include?(id)
      assert_equal "${{ !cancelled() && #{guard}(needs.changes.result != 'success' || #{selected}) }}", job["if"]
      release = event == "workflow_dispatch" || ref.start_with?("refs/tags/", "refs/heads/release/")
      !canceled && (release || !macos) && !(PUSH_ONLY.include?(id) && event == "pull_request") &&
        !(PULL_REQUEST_ONLY.include?(id) && event != "pull_request") &&
        (result != "success" || needed.none? { |group| skip.include?(group) })
    end.keys
  end

  def test_failed_selection_and_each_missing_or_invalid_field_run_every_job
    # Every job a push or a release can run; the floor build waits for a pull request.
    all = JOB_GROUPS.keys - PULL_REQUEST_ONLY
    docs = GROUPS.keys.to_h { |group| [group, "false"] }.merge("complete" => "true")
    assert_empty scheduled(docs)
    assert_equal %w[test test-floor crystal-alpha regex-on-mica windows-uploads],
                 scheduled(docs.merge("spec" => "true", "regex" => "true"))
    assert_equal %w[test test-macos test-floor crystal-alpha windows-uploads],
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
    # Outside a release event no macOS job is scheduled, even when the selection fails.
    linux = all - %w[test-macos linkage-macos]
    everything = docs.transform_values { "true" }
    # A pull request also leaves out the full Crystal 1.22.0 run and the Linux
    # linkage check, and builds the library on Crystal 1.22.0 instead.
    pull_request = JOB_GROUPS.keys - %w[test-macos linkage-macos] - PUSH_ONLY
    assert_equal %w[test floor-build crystal-alpha regex-on-mica lock-checksums windows-uploads], pull_request
    assert_equal %w[floor-build], scheduled(docs.merge("floor" => "true"), event: "pull_request", ref: "refs/pull/1/merge")
    assert_empty scheduled(docs.merge("floor" => "true"), event: "push", ref: "refs/heads/v2-dev")
    assert_empty scheduled(docs.merge("floor" => "true"), event: "workflow_dispatch")
    assert_equal %w[test crystal-alpha regex-on-mica windows-uploads],
                 scheduled(docs.merge("spec" => "true", "regex" => "true"), event: "pull_request", ref: "refs/pull/1/merge")
    assert_equal pull_request, scheduled({}, result: "failure", event: "pull_request", ref: "refs/pull/1/merge")
    assert_equal pull_request, scheduled(everything, event: "pull_request", ref: "refs/pull/1/merge")
    assert_equal linux, scheduled(everything, event: "push", ref: "refs/heads/v2-dev")
    assert_equal linux, scheduled({}, result: "failure", ref: "refs/heads/v2-dev")
    assert_equal linux, scheduled(everything, ref: "refs/heads/releases/v2")
    assert_equal all, scheduled(everything, event: "workflow_dispatch")
    assert_equal all, scheduled({}, result: "failure", ref: "refs/tags/v2.0.0")
    assert_equal all, scheduled(everything, ref: "refs/heads/release/v2")
  end

  def test_every_compute_check_keeps_its_name_and_selector_inputs
    linkage = "No PCRE2, no OpenSSL with -Dwithout_openssl, no libz with -Dwithout_zlib, on Crystal 1.22.2 on"
    # The split jobs add ", part N of M" on a pull request and nothing otherwise.
    names = ["Crystal 1.22.1 on ubuntu-24.04${{ matrix.part.label }}", "Crystal 1.22.1 on macos-15",
             "Crystal 1.22.0 on ubuntu-24.04", "Crystal 1.22.0 builds the library on ubuntu-24.04",
             "crystal-alpha 1.22.3-incremental-12 on ubuntu-24.04${{ matrix.part.label }}",
             "#{linkage} ubuntu-24.04", "#{linkage} macos-15", "Every regex runs on Mica",
             "shard.lock checksums verified by Minecart", "Multipart forms on Windows x86-64"]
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

  # The pull-request build uses the push-only floor job's verified tarball and
  # type-checks the minimal app, which requires src/amber whole.
  def test_floor_build_uses_the_floor_release_and_builds_the_whole_library
    floor = JOBS.fetch("floor-build")
    assert_equal JOBS.fetch("test-floor").fetch("env").slice("CRYSTAL_VERSION", "CRYSTAL_TARBALL", "CRYSTAL_SHA256"),
                 floor.fetch("env")
    assert_equal "1.22.0", floor.dig("env", "CRYSTAL_VERSION")
    assert_equal 15, floor["timeout-minutes"]
    runs = floor.fetch("steps").map { |step| step["run"] }.compact
    assert_includes runs.join("\n"), 'echo "$CRYSTAL_SHA256  $archive" | shasum -a 256 -c -'
    assert_includes runs, "shards install --frozen"
    assert_includes runs, "crystal build --no-codegen scripts/linkage/minimal_json_app.cr"
    assert_equal "crystal-1.22.0-1-linux-x86_64-bundled.tar.gz", floor.dig("env", "CRYSTAL_TARBALL")
    assert_equal "0ddf1bab1b4bc6659845b44a87da8bff4b49e9ffd82a30acaf6ab7cd57c05048", floor.dig("env", "CRYSTAL_SHA256")
    entry = File.read(File.join(ROOT, "scripts/linkage/minimal_json_app.cr"))
    assert_includes entry.lines.map(&:strip), 'require "../../src/amber"'
  end

  def test_manifest_requires_the_first_supported_http_parser
    manifest = YAML.safe_load(File.read(File.join(ROOT, "shard.yml")))
    assert_equal ">= 1.22.0, < 2.0", manifest.fetch("crystal")
  end

  def test_macos_runs_at_release_time_only
    fixture do |_base|
      [{"EVENT_NAME" => "push", "REF" => "refs/tags/v2.0.0"},
       {"EVENT_NAME" => "push", "REF" => "refs/heads/release/v2.0"},
       {"EVENT_NAME" => "workflow_dispatch", "REF" => "refs/heads/v2-dev"},
       {"EVENT_NAME" => "workflow_dispatch"}].each do |env|
        assert_equal GROUPS.keys, cli(env), env.inspect
      end
      # One step outside each release trigger skips macOS.
      [{"EVENT_NAME" => "push", "REF" => "refs/heads/v2-dev"},
       {"EVENT_NAME" => "push", "REF" => "refs/heads/release"},
       {"EVENT_NAME" => "push", "REF" => "refs/heads/releases/v2.0"},
       {"EVENT_NAME" => "push", "REF" => "refs/heads/v2-dev-other"},
       {"EVENT_NAME" => "push", "REF" => "refs/tags"},
       {"EVENT_NAME" => "push"},
       {"EVENT_NAME" => "pull_request", "REF" => "refs/tags/v2.0.0"},
       {"EVENT_NAME" => "schedule", "REF" => "refs/heads/release/v2.0"},
       {}].each do |env|
        assert_equal WITHOUT_MACOS, cli(env), env.inspect
      end
    end
  end

  def test_macos_check_resolves_when_its_jobs_are_skipped
    gate = JOBS.fetch("macos")
    assert_equal "macOS", gate.fetch("name")
    assert_equal %w[changes test-macos linkage-macos], gate.fetch("needs")
    assert_equal "${{ always() && github.event_name != 'pull_request' }}", gate.fetch("if")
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

