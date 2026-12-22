# frozen_string_literal: true

require "json"
require "minitest/autorun"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "check_private_fixes"

class PrivateFixesTest < Minitest::Test
  def advisory(patched, state: "draft")
    { "ghsa_id" => "GHSA-test", "state" => state, "vulnerabilities" => [{ "patched_versions" => patched }] }
  end

  def blocked?(patched, release, state: "draft")
    !PrivateFixes.blocking([advisory(patched, state: state)], release).empty?
  end

  def test_a_fix_promised_for_this_version_blocks_it
    assert blocked?("2.0.0-beta.23", "2.0.0-beta.23")
  end

  def test_a_fix_promised_for_an_earlier_version_blocks_it
    assert blocked?("2.0.0-beta.9", "2.0.0-beta.10")
  end

  def test_a_fix_promised_for_the_next_version_does_not_block
    refute blocked?("2.0.0-beta.10", "2.0.0-beta.9")
    refute blocked?("2.0.0-beta.24", "2.0.0-beta.23")
  end

  def test_the_final_version_comes_after_its_betas
    assert blocked?("2.0.0-beta.24", "2.0.0")
    refute blocked?("2.0.0", "2.0.0-beta.24")
  end

  def test_an_advisory_without_a_patched_version_blocks
    [nil, ""].each do |missing|
      assert_equal [["GHSA-test", "names no patched version"]],
        PrivateFixes.blocking([advisory(missing)], "2.0.0-beta.24")
    end
    assert_equal [["GHSA-test", "names no patched version"]],
      PrivateFixes.blocking([{ "ghsa_id" => "GHSA-test", "state" => "triage" }], "2.0.0")
  end

  def test_every_affected_package_needs_a_patched_version
    [nil, ""].each do |missing|
      entries = [{ "patched_versions" => "2.0.0-beta.25" }, { "patched_versions" => missing }]
      assert_equal [["GHSA-test", "names no patched version"]],
        PrivateFixes.blocking([advisory("").merge("vulnerabilities" => entries)], "2.0.0-beta.24")
    end
  end

  def test_a_patched_version_that_cannot_be_read_blocks
    ["2.0.0.beta.23", "2.0.0 beta 23", "2.0.0-beta-23", "2.0.0-beta.23.", "2.0", "next beta",
     "2.0.0-beta.25 or later", "2.0.0-beta.25,"].each do |text|
      assert_equal [["GHSA-test", "names a patched version that cannot be read"]],
        PrivateFixes.blocking([advisory(text)], "2.0.0-beta.24"), text
    end
  end

  def test_the_earliest_of_several_versions_decides
    refute blocked?("2.0.0-beta.25, 2.0.0-beta.26", "2.0.0-beta.24")
    assert_equal [["GHSA-test", "promises its fix in 2.0.0-beta.9"]],
      PrivateFixes.blocking([advisory("2.0.0-beta.10, 2.0.0-beta.9")], "2.0.0-beta.24")
  end

  def test_operators_and_a_leading_v_are_read
    [">= ", "> ", "= ", "v"].each do |prefix|
      due = PrivateFixes.blocking([advisory("#{prefix}2.0.0-beta.24")], "v2.0.0-beta.24")
      assert_match(/\Apromises its fix in v?2\.0\.0-beta\.24\z/, due.first.last, prefix)
      refute blocked?("#{prefix}2.0.0-beta.25", "v2.0.0-beta.24"), prefix
    end
  end

  def test_only_a_finished_advisory_never_blocks
    %w[published closed withdrawn].each { |state| refute blocked?("2.0.0-beta.23", "2.0.0-beta.23", state: state), state }
    ["draft", "triage", "new-state", nil].each { |state| assert blocked?("2.0.0-beta.23", "2.0.0-beta.23", state: state), state.inspect }
  end

  def test_no_advisories_block_nothing
    assert_empty PrivateFixes.blocking([], "2.0.0")
  end

  def test_an_empty_list_is_an_error_and_never_a_pass
    error = assert_raises(RuntimeError) { PrivateFixes.of_this_repository([]) }
    assert_match "the list is empty", error.message
  end

  def test_only_this_repository_counts
    here = { "html_url" => "https://github.com/amberframework/amber/security/advisories/GHSA-1" }
    there = { "html_url" => "https://github.com/amberframework/amber_cli/security/advisories/GHSA-2" }
    assert_equal [here], PrivateFixes.of_this_repository([there, here])
    error = assert_raises(RuntimeError) { PrivateFixes.of_this_repository([there]) }
    assert_equal "the list names no advisory of amberframework/amber", error.message
  end

  # Runs the script with a stand-in for `gh` that prints `answer` and exits with `status`.
  def run_script(*arguments, answer: "[]", status: 0)
    Dir.mktmpdir do |folder|
      File.write(File.join(folder, "answer.json"), answer)
      gh = File.join(folder, "gh")
      File.write(gh, "#!/bin/sh\ncat \"${0%/*}/answer.json\"\necho 'gh: HTTP 403' >&2\nexit #{status}\n")
      File.chmod(0o755, gh)
      path = [folder, ENV["PATH"]].join(File::PATH_SEPARATOR)
      output, error, result = Open3.capture3({ "PATH" => path }, RbConfig.ruby,
        File.join(__dir__, "check_private_fixes.rb"), *arguments)
      [result.exitstatus, output, error]
    end
  end

  def link(advisory)
    advisory.merge("html_url" => "https://github.com/amberframework/amber/security/advisories/GHSA-test")
  end

  def test_exit_1_names_an_advisory_from_a_later_page
    pages = [[link(advisory("2.0.0-beta.25"))], [link(advisory("2.0.0-beta.24"))]]
    status, output, = run_script("2.0.0-beta.24", answer: JSON.generate(pages))
    assert_equal 1, status
    assert_equal ["GHSA-test promises its fix in 2.0.0-beta.24",
                  "Release 2.0.0-beta.24 has to wait: merge these fixes first, or change the version they promise."],
      output.lines.map(&:chomp)
  end

  def test_exit_0_when_nothing_is_waiting
    status, output, = run_script("v2.0.0-beta.24", answer: JSON.generate([[link(advisory("2.0.0-beta.25"))]]))
    assert_equal [0, "No unpublished advisory is waiting for v2.0.0-beta.24.\n"], [status, output]
  end

  def test_exit_2_when_the_list_is_empty_or_gh_fails
    assert_equal [2, "", "check_private_fixes: the list is empty: sign in to gh as an owner of amberframework\n"],
      run_script("2.0.0", answer: "[[]]")
    assert_equal [2, "", "check_private_fixes: gh could not list the advisories: gh: HTTP 403\n"],
      run_script("2.0.0", status: 1)
  end

  def test_exit_2_without_exactly_one_version
    [[], ["beta"], ["2.0"], ["2.0.0-beta.24."], ["2.0.0-."], ["2.0.0-beta..24"], ["2.0.0", "2.0.1"]].each do |arguments|
      assert_equal [2, "", "usage: ruby scripts/check_private_fixes.rb VERSION\n"], run_script(*arguments)
    end
  end
end
