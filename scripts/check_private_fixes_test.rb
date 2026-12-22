# frozen_string_literal: true

require "minitest/autorun"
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
    assert blocked?(nil, "2.0.0-beta.24")
    assert blocked?("", "2.0.0-beta.24")
    assert_equal [["GHSA-test", "names no patched version"]],
      PrivateFixes.blocking([{ "ghsa_id" => "GHSA-test", "state" => "triage" }], "2.0.0")
  end

  def test_operators_and_a_leading_v_are_read
    assert blocked?(">= 2.0.0-beta.23", "v2.0.0-beta.23")
  end

  def test_a_published_or_closed_advisory_never_blocks
    refute blocked?("2.0.0-beta.23", "2.0.0-beta.23", state: "published")
    refute blocked?("2.0.0-beta.23", "2.0.0-beta.23", state: "closed")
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
  end
end
