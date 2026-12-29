#!/usr/bin/ruby
# frozen_string_literal: true

# ruby scripts/readme_versions_test.rb
#
# Runs docs/brand/source/readme_versions.rb in a small project of its own.
require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'tmpdir'
require 'yaml'
require_relative '../docs/brand/source/amber_kit'

class ReadmeVersionsTest < Minitest::Test
  SCRIPT = File.expand_path('../docs/brand/source/readme_versions.rb', __dir__)

  def assert_moves(old_version, new_version)
    Dir.mktmpdir do |project|
      File.write(File.join(project, 'shard.yml'), "version: #{new_version}\n")
      File.write(File.join(project, 'README.md'), "Amber #{old_version}. Measured on beta.17. Other series: 1.9.9 and 3.0.0.\n    version: #{old_version}\n")
      output, status = Open3.capture2e(RbConfig.ruby, SCRIPT, chdir: project)
      assert_equal "README.md names Amber #{new_version}\n", output
      assert_equal 0, status.exitstatus
      assert_equal "Amber #{new_version}. Measured on beta.17. Other series: 1.9.9 and 3.0.0.\n    version: #{new_version}\n", File.read(File.join(project, 'README.md'))
    end
  end

  def test_a_beta_gains_a_fourth_number
    assert_moves '2.0.0-beta.26', '2.0.0-beta.26.1'
  end

  def test_a_fourth_number_goes_with_its_beta
    assert_moves '2.0.0-beta.26.1', '2.0.0-beta.27'
  end

  def test_an_alpha_becomes_a_beta
    assert_moves '2.0.0-alpha.3', '2.0.0-beta.1'
  end

  def test_a_release_candidate_becomes_the_release
    assert_moves '2.0.0-rc.1', '2.0.0'
  end

  def test_a_patched_release_candidate_becomes_the_release
    assert_moves '2.0.0-rc.1.1', '2.0.0'
  end

  def test_a_final_version_gains_a_prerelease_number
    assert_moves '2.0.0', '2.0.0-beta.0'
  end

  def test_the_first_ci_job_runs_this_file
    ci = YAML.safe_load(File.read(File.expand_path('../.github/workflows/ci.yml', __dir__)), aliases: true)
    assert_includes ci.fetch('jobs').fetch('changes').fetch('steps').map { |step| step['run'] }, 'ruby scripts/readme_versions_test.rb'
  end

  def test_badge_tracks_the_release_channel
    assert_equal '2.0 BETA', AmberKit.release_badge('2.0.0-beta.0')
    assert_equal '2.0 BETA', AmberKit.release_badge('2.0.0-beta.26')
    assert_equal '2.0 BETA', AmberKit.release_badge('2.0.0-beta.26.1')
    assert_equal '2.0 RC', AmberKit.release_badge('2.0.0-rc.0')
    assert_equal '2.0 RC', AmberKit.release_badge('2.0.0-rc.1')
    assert_equal '2.0 RC', AmberKit.release_badge('2.0.0-rc.1.1')
    assert_equal '2.0', AmberKit.release_badge('2.0.0')
  end

  def test_badge_names_the_unsupported_version
    ['', nil, 2, '2.0.0-rc', '2.0.0-alpha.1', '2.0.0-beta.26.1.2', "2.0.0-rc.1\n"].each do |version|
      error = assert_raises(ArgumentError) { AmberKit.release_badge(version) }
      assert_equal "Unsupported Amber release version: #{version.inspect}", error.message
    end
  end
end
