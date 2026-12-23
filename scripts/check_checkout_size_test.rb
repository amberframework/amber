# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "rbconfig"
require "tmpdir"
require "yaml"

# Runs the script itself in small repositories built for each case.
class CheckCheckoutSizeTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  SCRIPT = File.join(__dir__, "check_checkout_size.rb")
  ADVICE = <<~TEXT
    Put large results in an archive on a GitHub release and commit its SHA-256 instead of the files.
    benchmarks/digitalocean/round28/harness/README.md, "Where the results live", shows how, with the scripts
    that pack, check and fetch such an archive.
  TEXT

  def setup
    @root = Dir.mktmpdir
    git("init", "-q")
  end

  def teardown
    FileUtils.rm_rf(@root)
  end

  def test_4_999_files_pass
    track(4_999)
    assert_equal ["4999 tracked files\n", "", 0], check
  end

  def test_5_000_files_fail
    track(5_000)
    assert_equal ["", "5000 tracked files; the limit is 4999.\n\n#{ADVICE}", 1], check
  end

  def test_no_file_passes
    assert_equal ["0 tracked files\n", "", 0], check
  end

  def test_added_files_one_byte_below_the_limit_pass
    base = commit("kept.txt" => 1)
    commit("a.json" => 12_000_000, "b/c.json" => 7_999_999)
    assert_equal ["3 tracked files, 19999999 bytes in added files\n", "", 0], check(base)
  end

  def test_added_files_at_the_limit_fail_and_the_largest_are_named
    base = commit("kept.txt" => 1)
    commit("a.json" => 12_000_000, "b/c.json" => 7_999_990, "1" => 1, "2" => 2, "3" => 3, "4" => 4)
    assert_equal ["", <<~TEXT + "\n#{ADVICE}", 1], check(base)
      The added files total 20000000 bytes; the limit is 19999999. The largest:
        12000000 a.json
        7999990 b/c.json
        4 4
        3 3
        2 2
    TEXT
  end

  def test_no_added_file_passes
    base = commit("kept.txt" => 1)
    assert_equal ["1 tracked files, 0 bytes in added files\n", "", 0], check(base)
  end

  def test_a_renamed_file_and_a_removed_one_add_nothing
    base = commit("results/old.json" => 20_000_000, "gone.json" => 20_000_001)
    git("mv", "results/old.json", "new.json")
    git("rm", "-q", "gone.json")
    commit({})
    assert_equal ["1 tracked files, 0 bytes in added files\n", "", 0], check(base)
  end

  def test_both_limits_are_reported_together
    base = commit("kept.txt" => 1)
    track(5_000)
    commit("a.json" => 20_000_000)
    output, error, status = check(base)
    assert_equal ["", 1], [output, status]
    assert_equal "5002 tracked files; the limit is 4999.\nThe added files total 20000000 bytes; the limit is 19999999. The largest:",
                 error.lines.first(2).join.chomp
  end

  def test_an_unknown_base_is_an_error_and_not_a_pass
    commit("kept.txt" => 1)
    output, error, status = check("0" * 40)
    assert_equal ["", 2], [output, status]
    assert_match(/\Agit diff: .*#{"0" * 40}/, error)
  end

  def test_a_wrong_argument_shows_the_usage
    [["a", "b"], ["--help"], [""]].each do |arguments|
      assert_equal ["", "usage: check_checkout_size.rb [BASE]\n", 1], check(*arguments)
    end
  end

  # The job reads the merge commit GitHub makes for a pull request; its first parent is the target branch.
  def test_the_workflow_runs_the_check_and_both_tests_on_every_pull_request
    workflow = YAML.safe_load(File.read(File.join(ROOT, ".github/workflows/checkout-size.yml")))
    events = workflow.fetch(true) # YAML 1.1 reads the key `on` as true
    assert_equal({"push" => {"branches" => ["v2-dev"]}, "pull_request" => nil}, events)
    steps = workflow.fetch("jobs").fetch("checkout-size").fetch("steps")
    assert_equal 2, steps.first.fetch("with").fetch("fetch-depth")
    commands = steps.map { |step| step["run"] }.compact.join("\n")
    assert_includes commands, "ruby scripts/check_checkout_size_test.rb"
    assert_includes commands, "ruby benchmarks/digitalocean/round28/harness/test/raw_results_test.rb"
    assert_includes commands, "ruby scripts/check_checkout_size.rb ${{ github.event_name == 'pull_request' && 'HEAD^1' || '' }}"
  end

  private

  def check(*arguments)
    output, error, status = Open3.capture3(RbConfig.ruby, SCRIPT, *arguments, chdir: @root)
    [output, error, status.exitstatus]
  end

  # Puts this many paths in the index, all with the same empty contents.
  def track(count)
    empty = git("hash-object", "-w", "--stdin").strip
    git("update-index", "--index-info", input: (1..count).map { |number| "100644 #{empty}\tdata/#{number}.json\n" }.join)
  end

  # Commits files of these sizes and returns the commit. Each file has its own contents.
  def commit(sizes)
    sizes.each do |path, bytes|
      FileUtils.mkdir_p(File.dirname(File.join(@root, path)))
      File.binwrite(File.join(@root, path), (path * 9)[0, bytes].ljust(bytes, "\0"))
      git("add", path)
    end
    git("-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false", "commit", "-q", "-m", "Files")
    git("rev-parse", "HEAD").strip
  end

  def git(*arguments, input: "")
    output, status = Open3.capture2("git", "-C", @root, *arguments, stdin_data: input)
    assert status.success?, "git #{arguments.join(" ")}"
    output
  end
end
