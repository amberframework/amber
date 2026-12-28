#!/usr/bin/ruby
# frozen_string_literal: true

# ruby scripts/install_pinned_minecart_test.rb
#
# Runs scripts/install_pinned_minecart.sh with releases and repositories made
# here, so each refusal happens on purpose and without the network.
require 'digest'
require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'

class InstallPinnedMinecartTest < Minitest::Test
  SCRIPT = File.expand_path('install_pinned_minecart.sh', __dir__)

  SOURCE_COMMIT = '44b4fa5db2d3537a9475392308245a085f68a177'
  SOURCE_TREE = '5d510d21374c11042f38e509c65db25cc779a4ac'
  PINS = {
    'Linux-x86_64' => 'bdac271529cb95434ba75a0ccc6be963703d277c7ba6fecb7b98f63412d851a3',
    'Darwin-arm64' => '1189c150d9e6f51ab15dec1e3b01a3202c88406155b1cb34a268f29f7453aea4'
  }.freeze

  def setup
    @root = Dir.mktmpdir('pinned-minecart')
    @github_path = File.join(@root, 'github_path')
    FileUtils.touch(@github_path)
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def install(platform)
    Open3.capture2e({
      'RUNNER_TEMP' => @root, 'GITHUB_PATH' => @github_path, 'MINECART_PLATFORM' => platform,
      'MINECART_RELEASE_URL' => "file://#{@root}/release",
      'MINECART_SOURCE_REPOSITORY' => File.join(@root, 'source')
    }, 'bash', SCRIPT)
  end

  def assert_nothing_installed
    assert_empty File.read(@github_path)
    assert_empty Dir[File.join(@root, 'amber-pinned-minecart/bin/*')]
  end

  def publish(archive)
    FileUtils.mkdir_p(File.join(@root, 'release'))
    File.write(File.join(@root, 'release', archive), 'another archive')
  end

  { 'Linux-x86_64' => 'minecart-linux-x86_64.tar.gz',
    'Darwin-arm64' => 'minecart-darwin-arm64.tar.gz' }.each do |platform, archive|
    define_method("test_an_archive_with_another_sha256_is_refused_on_#{platform}") do
      publish(archive)
      output, status = install(platform)
      assert_equal 1, status.exitstatus
      actual = Digest::SHA256.hexdigest('another archive')
      assert_equal "#{archive} has sha256 #{actual}, expected #{PINS.fetch(platform)}\n", output
      assert_nothing_installed
      refute File.exist?(File.join(@root, 'amber-pinned-minecart', archive))
    end

    define_method("test_a_missing_archive_is_refused_on_#{platform}") do
      output, status = install(platform)
      assert_equal 1, status.exitstatus
      assert_equal "#{archive} could not be downloaded from file://#{@root}/release", output.lines.last.chomp
      assert_nothing_installed
    end
  end

  def test_a_machine_without_a_release_binary_asks_for_the_source
    output, status = install('Linux-aarch64')
    assert_equal 128, status.exitstatus
    assert_includes output, "fatal: '#{@root}/source' does not appear to be a git repository"
    assert_nothing_installed
  end

  def test_a_source_with_another_commit_is_refused
    source = File.join(@root, 'source')
    git = ['git', '-C', source, '-c', 'user.name=Test', '-c', 'user.email=test@example.org']
    assert system('git', 'init', '-q', source)
    FileUtils.mkdir_p(File.join(source, 'bin'))
    File.write(File.join(source, 'bin/minecart'), 'fixture')
    assert system(*git, 'add', 'bin/minecart')
    assert system(*git, '-c', 'commit.gpgsign=false', 'commit', '-q', '-m', 'Another commit')
    actual, status = Open3.capture2(*git, 'log', '-1', '--format=commit %H, tree %T')
    assert status.success?
    assert system(*git, 'tag', 'v2025.11.25.15')
    output, status = install('Linux-aarch64')
    assert_equal 1, status.exitstatus
    assert_equal "The Minecart source is #{actual.chomp}, expected commit #{SOURCE_COMMIT}, tree #{SOURCE_TREE}\n",
                 output.lines.last
    assert_nothing_installed
  end

  def test_an_empty_platform_means_this_machine
    this_machine = "#{`uname -s`.chomp}-#{`uname -m`.chomp}"
    output, status = install(this_machine)
    expected = output.lines.last
    refute_nil expected
    assert_equal PINS.key?(this_machine) ? 1 : 128, status.exitstatus
    assert_nothing_installed
    ['', nil].each do |platform|
      result, code = install(platform)
      assert_equal status.exitstatus, code.exitstatus
      assert_equal expected, result.lines.last
      assert_nothing_installed
    end
  end
end
