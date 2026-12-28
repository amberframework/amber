# frozen_string_literal: true

# ruby scripts/check_package_test.rb
#
# ThisRepositoryTest checks the committed .minecart-exclude and a copy of this
# commit. CheckPackageTest runs the script in a small repository of its own.
require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'socket'
require 'tmpdir'

LIST_OF_DEVELOPMENT_ROOTS = %w[benchmarks examples fixtures spec scripts .github].freeze
RULE_TEXT = "#{LIST_OF_DEVELOPMENT_ROOTS.join("\n")}\n"

module RunsCheckPackage
  def setup
    @scratch = Dir.mktmpdir
    @installed = File.join(@scratch, 'installed')
  end

  def teardown
    FileUtils.chmod_R('u+rwx', @scratch)
    FileUtils.remove_entry(@scratch)
  end

  def git(source, *arguments)
    output, status = Open3.capture2e('git', '-C', source, *arguments)
    assert status.success?, output
    output
  end

  # What the installer leaves: the commit without the development folders, and lib.
  def install(source)
    FileUtils.mkdir_p(@installed)
    archive = File.join(@scratch, 'commit.tar')
    git(source, 'archive', '--output', archive, 'HEAD')
    assert system('tar', '-xf', archive, '-C', @installed)
    LIST_OF_DEVELOPMENT_ROOTS.each { |root| FileUtils.rm_rf(File.join(@installed, root)) }
    File.symlink('..', File.join(@installed, 'lib'))
  end

  def check(source, *arguments)
    Open3.capture3(RbConfig.ruby, File.join(source, 'scripts/check_package.rb'), *arguments, chdir: @scratch)
  end
end

class ThisRepositoryTest < Minitest::Test
  include RunsCheckPackage

  SOURCE = File.expand_path('..', __dir__)

  def test_the_committed_rule_names_exactly_the_development_folders
    assert_equal RULE_TEXT, git(SOURCE, 'show', 'HEAD:.minecart-exclude')
    LIST_OF_DEVELOPMENT_ROOTS.each { |root| refute_empty git(SOURCE, 'ls-tree', 'HEAD', "#{root}/"), root }
  end

  def test_a_copy_of_this_commit_without_the_development_folders_passes
    install(SOURCE)
    output, errors, status = check(SOURCE, @installed)
    assert status.success?, errors
    assert_match(/\A[1-9][0-9]* retained files match Git\n\z/, output)
  end
end

class CheckPackageTest < Minitest::Test
  include RunsCheckPackage

  USAGE = 'usage: ruby scripts/check_package.rb INSTALLED_DIRECTORY'

  def setup
    super
    @source = File.join(@scratch, 'source')
    LIST_OF_DEVELOPMENT_ROOTS.each { |root| put("#{root}/notes.txt", 'development') }
    put('.minecart-exclude', RULE_TEXT)
    put('scripts/check_package.rb', File.read(File.join(__dir__, 'check_package.rb'), encoding: 'UTF-8'))
    put('src/package.cr', 'module Package; end')
    put('src/empty.cr', '')
    put('bin/start', '#!/bin/sh', 0o755)
    File.symlink('package.cr', File.join(@source, 'src/link.cr'))
    git(@source, 'init', '--quiet')
    commit
    install(@source)
  end

  def put(path, text, mode = 0o644)
    place = File.join(@source, path)
    FileUtils.mkdir_p(File.dirname(place))
    File.write(place, text)
    File.chmod(mode, place)
  end

  def commit
    git(@source, 'add', '--all')
    git(@source, '-c', 'user.name=Test', '-c', 'user.email=test@example.org', 'commit', '--quiet', '--message', 'Files')
  end

  def installed(path)
    File.join(@installed, path)
  end

  def refused(message, *arguments)
    output, errors, status = check(@source, *(arguments.empty? ? [@installed] : arguments))
    assert_equal ["#{message}\n", '', 1], [errors, output, status.exitstatus]
  end

  def test_the_exact_copy_passes
    output, errors, status = check(@source, @installed)
    assert_equal ["5 retained files match Git\n", '', 0], [output, errors, status.exitstatus]
  end

  def test_a_link_to_the_installed_copy_passes
    File.symlink(@installed, File.join(@scratch, 'link'))
    assert check(@source, File.join(@scratch, 'link')).last.success?
  end

  def test_uncommitted_edits_in_the_checkout_change_nothing
    put('.minecart-exclude', 'edited')
    put('src/package.cr', 'edited')
    assert check(@source, @installed).last.success?
  end

  def test_each_development_folder_is_refused
    LIST_OF_DEVELOPMENT_ROOTS.each do |root|
      Dir.mkdir(installed(root))
      refused "development root installed: #{root}"
      Dir.rmdir(installed(root))
      File.symlink('missing', installed(root))
      refused "development root installed: #{root}"
      File.delete(installed(root))
    end
  end

  def test_a_missing_or_different_rule_is_refused
    texts = [RULE_TEXT.chomp, '', "#{RULE_TEXT}src\n", RULE_TEXT.lines.drop(1).join, RULE_TEXT.lines.reverse.join, "é\n"]
    texts.each do |text|
      File.binwrite(File.join(@source, '.minecart-exclude'), text)
      commit
      refused 'package rule mismatch'
    end
    File.delete(File.join(@source, '.minecart-exclude'))
    commit
    refused 'package rule mismatch'
    File.symlink('src/package.cr', File.join(@source, '.minecart-exclude'))
    commit
    refused 'package rule mismatch'
  end

  def test_a_changed_file_is_refused
    File.write(installed('src/empty.cr'), ' ')
    refused 'runtime file mismatch: src/empty.cr is changed'
  end

  def test_a_changed_mode_is_refused
    File.chmod(0o644, installed('bin/start'))
    refused 'runtime file mismatch: bin/start is changed'
  end

  def test_a_changed_link_is_refused
    File.delete(installed('src/link.cr'))
    File.symlink('empty.cr', installed('src/link.cr'))
    refused 'runtime file mismatch: src/link.cr is changed'
  end

  def test_a_socket_in_place_of_a_file_is_refused
    Dir.chdir(installed('src')) do
      File.delete('empty.cr')
      UNIXServer.new('empty.cr').close
    end
    refused 'runtime file mismatch: src/empty.cr is changed'
  end

  def test_a_missing_file_is_refused
    File.delete(installed('src/empty.cr'))
    refused 'runtime file mismatch: src/empty.cr is missing'
  end

  def test_an_extra_file_is_refused
    File.write(installed('src/more.cr'), '')
    refused 'runtime file mismatch: src/more.cr is extra'
  end

  def test_only_the_installers_own_lib_link_is_accepted
    File.delete(installed('lib'))
    assert check(@source, @installed).last.success?
    File.symlink('src', installed('lib'))
    refused 'runtime file mismatch: lib is extra'
  end

  def test_a_folder_that_links_to_the_checkout_is_refused
    FileUtils.rm_r(installed('src'))
    File.symlink(File.join(@source, 'src'), installed('src'))
    refused 'runtime file mismatch: src is extra'
  end

  def test_an_empty_folder_is_refused
    Dir.mkdir(installed('src/more'))
    refused 'runtime file mismatch: src/more is extra'
    Dir.rmdir(installed('src/more'))
    File.delete(installed('lib'))
    Dir.mkdir(installed('lib'))
    refused 'runtime file mismatch: lib is extra'
  end

  def test_an_unreadable_file_or_folder_is_refused
    skip 'root reads every file' if Process.uid.zero?
    { 'src/package.cr' => 0o644, 'src' => 0o755 }.each do |path, mode|
      File.chmod(0, installed(path))
      output, errors, status = check(@source, @installed)
      File.chmod(mode, installed(path))
      assert_match(/\Acannot read the installed copy: Permission denied .*#{Regexp.escape(path)}\n\z/, errors)
      assert_equal ['', 1], [output, status.exitstatus]
    end
  end

  def test_anything_but_one_folder_is_refused
    [[''], [File.join(@scratch, 'absent')], [installed('src/package.cr')], [@installed, @installed]].each do |arguments|
      refused USAGE, *arguments
    end
    output, errors, status = check(@source)
    assert_equal ["#{USAGE}\n", '', 1], [errors, output, status.exitstatus]
  end

  def test_a_folder_without_a_commit_is_refused
    FileUtils.rm_rf(File.join(@source, '.git'))
    output, errors, status = check(@source, @installed)
    assert_includes errors, "cannot read this commit: git ls-tree failed\n"
    assert_equal ['', 1], [output, status.exitstatus]
  end

  def test_only_top_level_names_are_special
    put('src/spec/nested.cr', '')
    put('specs/keep.cr', '')
    commit
    FileUtils.rm_r(@installed)
    install(@source)
    output, errors, status = check(@source, @installed)
    assert_equal ["7 retained files match Git\n", '', 0], [output, errors, status.exitstatus]
    File.symlink('..', installed('src/lib'))
    refused 'runtime file mismatch: src/lib is extra'
  end
end
