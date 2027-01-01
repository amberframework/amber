#!/usr/bin/ruby
# frozen_string_literal: true

# ruby scripts/version_references_test.rb
#
# ThisRepositoryTest reads scripts/version_references.yml, so it tests the
# settings of whichever repository holds it. The other tests use a small
# project of their own.
require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'tmpdir'
require 'yaml'
require_relative 'version_references'

module RunsTheScript
  SCRIPT = File.join(__dir__, 'version_references.rb')

  def setup
    @root = Dir.mktmpdir
    put('scripts/version_references.rb', File.read(SCRIPT, encoding: 'UTF-8'))
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def put(path, text)
    FileUtils.mkdir_p(File.dirname(File.join(@root, path)))
    File.binwrite(File.join(@root, path), text)
  end

  def get(path)
    File.read(File.join(@root, path), encoding: 'UTF-8')
  end

  def run_script(command)
    output, status = Open3.capture2e(RbConfig.ruby, File.join(@root, 'scripts/version_references.rb'), command)
    assert_equal 1, status.exitstatus, output unless status.success?
    [output.force_encoding('UTF-8'), status.success?]
  end

  def assert_passes(command = 'check')
    output, passed = run_script(command)
    assert passed, output
    output
  end

  # Changes the place the script itself reads as the reference's version.
  def make_stale(reference, stale_version)
    text = get(reference['path'])
    _, offsets = VersionReferences.new(@root).versions_at(reference).first
    text[offsets] = stale_version
    put(reference['path'], text)
  end

  def assert_check_names(*list_of_texts)
    output, passed = run_script('check')
    refute passed, 'check passed'
    list_of_texts.each { |text| assert_includes output, text }
  end
end

class ThisRepositoryTest < Minitest::Test
  include RunsTheScript

  REPOSITORY = File.expand_path('..', __dir__)
  SETTINGS = YAML.safe_load(File.read(File.join(__dir__, 'version_references.yml'), encoding: 'UTF-8'))
  LIST_OF_REFERENCES = (SETTINGS['references'] || []) + (SETTINGS['generated'] || []).flat_map { |group| group['files'] }

  def setup
    super
    this_repository = VersionReferences.new(REPOSITORY)
    @stale_version = this_repository.current_version == '0.0.1' ? '0.0.2' : '0.0.1'
    this_repository.paths.each { |path| put(path, File.binread(File.join(REPOSITORY, path))) }
  end

  def test_check_passes
    assert_passes
  end

  # Take the targets from the guides themselves so dropping a declaration cannot drop its test.
  CANDIDATE = 'docs/release-candidate-1'
  GUIDES = {'first-app' => 2, 'install' => 1, 'upgrade' => 6, 'testing' => 1}.freeze

  def test_each_candidate_amber_version_must_match_the_manifest
    version = VersionReferences.new(@root).current_version
    GUIDES.each do |guide, count|
      path = "#{CANDIDATE}/#{guide}.md"
      lines = get(path).lines
      targets = lines.each_index.select { |i| lines[i].include?(version) }
      assert_equal count, targets.size, path
      targets.each do |i|
        changed = lines.dup
        changed[i] = lines[i].sub(version, @stale_version)
        put(path, changed.join)
        error = "#{path}:#{i + 1}: shows #{@stale_version}, the current version is #{version}; " \
                "run `ruby scripts/version_references.rb write`\n1 version reference problem(s)\n"
        assert_equal [error, false], run_script('check'), "#{path}:#{i + 1}"
      end
      put(path, lines.join)
    end
  end

  def test_a_missing_or_extra_candidate_reference_is_refused
    version = VersionReferences.new(@root).current_version
    targets = LIST_OF_REFERENCES.select { |ref| ref['path'].start_with?("#{CANDIDATE}/") }
    refute_empty targets
    targets.each do |ref|
      path, text, count = ref.fetch('path'), ref.fetch('text'), ref.fetch('count', 1)
      original = get(path)
      target = text.sub('{version}', version)
      missing = original.sub(target, text.sub('{version}', ''))
      extra = "#{original}\n#{target}\n"
      {count - 1 => missing, count + 1 => extra}.each do |found, changed|
        put(path, changed)
        error = "#{path}: the declared text #{text.inspect} is here #{found} times, expected #{count}\n"
        assert_equal ["#{error}1 version reference problem(s)\n", false], run_script('check'), path
      end
      put(path, original)
    end
  end

  def test_write_updates_only_the_candidate_targets_and_leaves_history
    version = VersionReferences.new(@root).current_version
    paths = GUIDES.keys.map { |guide| "#{CANDIDATE}/#{guide}.md" }
    expected = paths.map { |path| [path, get(path).gsub(version, @stale_version)] }
    %W[CHANGELOG.md RELEASE_NOTES_V2_RC1.md #{CANDIDATE}/known-issues.md].each { |path| expected << [path, get(path)] }
    put('shard.yml', get('shard.yml').sub("version: #{version}", "version: #{@stale_version}"))
    assert_passes('write')
    expected.each { |path, text| assert_equal text, get(path), path }
    refute_includes assert_passes('write'), 'updated'
  end

  def test_the_version_check_runs_on_pull_requests_and_release_and_development_pushes
    workflow = YAML.safe_load(File.read(File.join(REPOSITORY, '.github/workflows/version-references.yml')))
    assert_equal({'push' => {'branches' => %w[v2-dev release/**]}, 'pull_request' => nil}, workflow['on'] || workflow[true])
    job = workflow.fetch('jobs').fetch('version-references')
    refute job.key?('if')
    steps = job.fetch('steps').reject { |step| step.key?('if') }
    assert_includes steps.map { |step| step['run'] }, 'ruby scripts/version_references.rb check'
  end

  def test_release_candidate_notes_are_history_but_an_ordinary_page_is_checked
    version = VersionReferences.new(@root).current_version
    put("#{CANDIDATE}/known-issues.md", "An issue reported on Amber #{version}.\n")
    put('RELEASE_NOTES_V2_RC0.md', "Amber #{version}")
    put('RELEASE_NOTES_V2_RC1.md', "Amber #{version}")
    put('RELEASE_NOTES_V2_RC1_1.md', "Amber #{version}")
    assert_passes
    guide = "#{CANDIDATE}/testing.md"
    put(guide, "#{get(guide)}\nAmber #{version}\n")
    put('RELEASE_NOTES_V2_RC.md', "Amber #{version}")
    put('other.md', "Amber #{version}")
    assert_check_names("#{guide}:", 'RELEASE_NOTES_V2_RC.md:1', 'other.md:1', "#{version} is typed here by hand")
  end

  def test_check_catches_each_declared_reference_when_it_is_stale
    LIST_OF_REFERENCES.each do |reference|
      path = reference['path']
      original = get(path)
      make_stale(reference, @stale_version)
      assert_check_names(path, "shows #{@stale_version}")
      put(path, original)
    end
  end

  def test_check_catches_a_version_in_each_version_free_file
    (SETTINGS['version_free'] || []).flat_map { |glob| Dir.glob(glob, base: @root) }.each do |path|
      original = get(path)
      put(path, "#{original}\n| 0.2.x | yes |\n")
      assert_check_names("#{path}:", 'names 0.2.x')
      put(path, original)
    end
  end
end

class SmallProjectTest < Minitest::Test
  include RunsTheScript

  SETTINGS = <<~'YAML'
    source: {path: shard.yml, text: "\nversion: {version}\n"}
    previous: {path: CHANGELOG.md, text: "\n## {version} ("}
    references:
      - {path: README.md, text: "github: example/pebble\n    version: {version}\n"}
    generated:
      - command: [ruby, draw_badge.rb]
        files: [{path: docs/badge.svg, text: "Version {version}."}]
    scan: [README.md, docs/**/*]
    version_free: [SECURITY.md]
    history_files: [docs/benchmarks.md]
    history_words: [since]
    allowed_text: [{path: docs/guide.md, text: "libpebble 1.4.0"}]
  YAML

  def setup
    super
    put('scripts/version_references.yml', SETTINGS)
    put('shard.yml', "name: pebble\nversion: 1.4.0\n")
    put('CHANGELOG.md', "# Changelog\n\n## 1.4.0 (2026-12-01)\n\n## 1.3.9 (2026-11-01)\n")
    put('README.md', "  pebble:\n    github: example/pebble\n    version: 1.4.0\n  other:\n    github: example/other\n    version: 1.2.3\n")
    put('SECURITY.md', "The latest release is supported, over TLS 1.3.\n")
    put('docs/guide.md', "Streams, since 1.3.9, read what libpebble 1.4.0 reads.\n")
    put('docs/benchmarks.md', "Measured on 1.3.9.\n")
    put('docs/badge.svg', '<desc>Version 1.4.0.</desc>')
    put('docs/photo.png', "\x89PNG\x00 1.4.0".b)
    put('draw_badge.rb', %q(File.write('docs/badge.svg', "<desc>Version #{File.read('shard.yml')[/^version: (.+)$/, 1]}.</desc>")))
  end

  def test_history_other_projects_and_binary_files_pass
    assert_includes assert_passes, 'agrees with 1.4.0 (previous version: 1.3.9)'
  end

  def test_check_catches_a_stale_support_table
    put('SECURITY.md', "| Version | Fixes |\n|---|---|\n| 0.2.x | yes |\n| 1.4.0 | yes |\n")
    assert_check_names('SECURITY.md:3: names 0.2.x', 'SECURITY.md:4: names 1.4.0')
  end

  def test_check_catches_a_stale_readme_and_badge
    put('README.md', get('README.md').sub('1.4.0', '1.3.9'))
    put('docs/badge.svg', '<desc>Version 1.3.9.</desc>')
    assert_check_names('README.md:3: shows 1.3.9', 'docs/badge.svg:1: shows 1.3.9', '2 version reference problem(s)')
  end

  def test_check_catches_undeclared_current_and_previous_versions_and_series
    put('docs/guide.md', "#{get('docs/guide.md')}Install 1.4.0.\nOr v1.3.9.\nAny 1.4.x works.\n")
    assert_check_names('docs/guide.md:2: 1.4.0 is typed', 'docs/guide.md:3: 1.3.9 is typed', 'docs/guide.md:4: 1.4.x is typed', 'belongs to another project')
  end

  def test_longer_versions_are_other_versions
    put('docs/guide.md', "#{get('docs/guide.md')}11.4.0, 1.4.01, 1.4.0.2 and 1.4.0-beta.2\n")
    assert_passes
  end

  def test_check_catches_a_declared_reference_that_is_gone
    put('README.md', "Pebble\n")
    assert_check_names('README.md: the declared text', 'is here 0 times, expected 1')
  end

  def test_check_refuses_a_scan_entry_that_matches_nothing
    put('scripts/version_references.yml', SETTINGS.sub('docs/**/*', 'guides/*'))
    assert_check_names('`scan` entry guides/* matches no file')
  end

  def test_write_updates_text_and_generated_files_and_leaves_history
    history = %w[CHANGELOG.md SECURITY.md docs/guide.md docs/benchmarks.md].map { |path| [path, get(path)] }
    put('shard.yml', "name: pebble\nversion: 1.5.0-beta.1\n")
    assert_check_names('README.md:3: shows 1.4.0, the current version is 1.5.0-beta.1')

    output = assert_passes('write')
    assert_includes output, 'updated README.md'
    assert_includes output, 'updated docs/badge.svg'
    assert_includes get('README.md'), "example/pebble\n    version: 1.5.0-beta.1\n"
    assert_includes get('README.md'), "example/other\n    version: 1.2.3\n"
    assert_equal '<desc>Version 1.5.0-beta.1.</desc>', get('docs/badge.svg')
    history.each { |path, text| assert_equal text, get(path) }
    refute_includes assert_passes('write'), 'updated'
  end

  def test_check_catches_two_part_versions_in_a_version_free_file
    put('SECURITY.md', "| 0.2 | yes |\n| < 0.3 | upgrade to 0.4 |\nVersion 0.5 and v0.6\n")
    assert_check_names('SECURITY.md:1: names 0.2', 'SECURITY.md:2: names 0.3', 'SECURITY.md:2: names 0.4',
                       'SECURITY.md:3: names 0.5', 'SECURITY.md:3: names 0.6')
  end

  def test_protocol_versions_and_allowed_text_pass_in_a_version_free_file
    put('SECURITY.md', "| TLS 1.3 | yes |\nTLSv1.3 over HTTP/1.1. It may bind 127.0.0.1 only.\n")
    assert_check_names('SECURITY.md:2: names 127.0.0.1', '1 version reference problem(s)')
    settings(/allowed_text: \[/, 'allowed_text: [{path: SECURITY.md, text: "bind 127.0.0.1"}, ')
    assert_passes
  end

  def test_version_free_takes_globs
    settings('[SECURITY.md]', '["SEC*.md"]')
    assert_passes
    put('SECURITY.md', "| 0.2.x | yes |\n")
    assert_check_names('SECURITY.md:1: names 0.2.x')
  end

  def test_write_leaves_a_longer_constant_name_alone
    settings("references:\n", "references:\n  - {path: pebble.cr, text: 'VERSION = \"{version}\"'}\n")
    put('pebble.cr', %(MIN_TLS_VERSION = "3.0.7"\nVERSION = "1.3.9"\n))
    assert_passes('write')
    assert_equal %(MIN_TLS_VERSION = "3.0.7"\nVERSION = "1.4.0"\n), get('pebble.cr')
  end

  def test_make_stale_leaves_a_longer_constant_name_alone
    settings("references:\n", "references:\n  - {path: pebble.cr, text: 'VERSION = \"{version}\"'}\n")
    put('pebble.cr', %(MIN_TLS_VERSION = "3.0.7"\nVERSION = "1.4.0"\n))
    assert_passes
    make_stale({ 'path' => 'pebble.cr', 'text' => 'VERSION = "{version}"' }, '0.0.1')
    assert_equal %(MIN_TLS_VERSION = "3.0.7"\nVERSION = "0.0.1"\n), get('pebble.cr')
    assert_check_names('pebble.cr:2: shows 0.0.1')
  end

  def test_write_changes_nothing_when_a_text_matches_more_places_than_declared
    settings("references:\n", "references:\n  - {path: pins.txt, text: 'pin {version}'}\n")
    put('pins.txt', "pin 1.3.9\npin 3.0.7\n")
    put('README.md', get('README.md').sub('1.4.0', '1.3.9'))
    before = [get('pins.txt'), get('README.md')]
    output, passed = run_script('write')
    refute passed
    assert_includes output, 'pins.txt: the declared text "pin {version}" is here 2 times, expected 1'
    assert_equal before, [get('pins.txt'), get('README.md')]

    settings("'pin {version}'", "'pin {version}', count: 2")
    assert_passes('write')
    assert_equal "pin 1.4.0\npin 1.4.0\n", get('pins.txt')
  end

  def test_a_prerelease_suffix_is_read_whole
    settings("references:\n", "references:\n  - {path: pin.txt, text: 'v{version}'}\n")
    %w[1.4.0-preview.3 1.4.0-beta 1.4.0-beta.20.1].each do |version|
      put('pin.txt', "v#{version}\n")
      assert_check_names("pin.txt:1: shows #{version},")
      assert_passes('write')
      assert_equal "v1.4.0\n", get('pin.txt')
    end
    put('shard.yml', "name: pebble\nversion: 1.5.0-dev\n")
    assert_includes assert_passes('write'), 'agrees with 1.5.0-dev'
  end

  def test_write_keeps_hyphenated_text_after_a_version
    settings("references:\n", "references:\n  - {path: install.txt, text: 'v{version}'}\n")
    put('README.md', get('README.md').sub('1.4.0', '1.3.9'))
    readme = get('README.md')
    ['v1.4.0-darwin-arm64.tar.gz', 'v1.3.8-compatible build', 'v1.3.8-beta-testers', 'badge/v1.4.0--beta.1-blue'].each do |text|
      put('install.txt', "Pebble\n#{text}\n")
      output, passed = run_script('write')
      refute passed, output
      assert_includes output, 'install.txt:2: `write` cannot tell where the version ends in 1.'
      assert_equal ["Pebble\n#{text}\n", readme], [get('install.txt'), get('README.md')]
    end

    settings("'v{version}'", "'v{version}-darwin-arm64.tar.gz'")
    put('install.txt', "v1.3.8-darwin-arm64.tar.gz\n")
    assert_passes('write')
    assert_equal "v1.4.0-darwin-arm64.tar.gz\n", get('install.txt')
  end

  def test_write_replaces_a_previous_version_with_an_unknown_ending
    put('CHANGELOG.md', "# Changelog\n\n## 1.4.0 (2026-12-01)\n\n## 1.4.0-nightly (2026-11-01)\n")
    put('README.md', get('README.md').sub('1.4.0', '1.4.0-nightly'))
    assert_passes('write')
    assert_includes get('README.md'), "example/pebble\n    version: 1.4.0\n"
  end

  def test_check_refuses_a_previous_text_that_matches_nothing
    put('CHANGELOG.md', "# Changelog\n\n## [1.4.0] - 2026-12-01\n")
    assert_check_names('CHANGELOG.md: no version at the `previous` text')
    put('CHANGELOG.md', "# Changelog\n\n## 1.4.0 (2026-12-01)\n")
    assert_passes
  end

  def test_untracked_files_are_left_out_of_a_git_checkout
    git('init', '-q')
    git('add', '.')
    put('docs/index.html', 'Pebble 1.4.0')
    assert_passes
    git('add', '.')
    assert_check_names('docs/index.html:1: 1.4.0 is typed')
  end

  def test_history_words_accept_markdown_and_series
    put('docs/guide.md', "#{get('docs/guide.md')}Since `1.3.9`, since **1.3.9**, since version 1.3.9, since 1.3.x.\n")
    assert_passes
  end

  def test_settings_mistakes_name_the_settings_file
    ['', 'source: [', "scan: [README.md]\n", SETTINGS.sub('[since]', '[on]'), SETTINGS.sub('command:', 'comand:'),
     SETTINGS.sub('source:', 'sauce:'),
     *['"1"', '0', '1.5'].map { |count| SETTINGS.sub('{path: README.md,', "{path: README.md, count: #{count},") }].each do |text|
      put('scripts/version_references.yml', text)
      output, passed = run_script('check')
      refute passed
      assert_match(%r{\Ascripts/version_references\.yml: .+\n\z}, output)
    end
  end

  def test_write_fails_when_a_generator_fails
    put('draw_badge.rb', 'exit 1')
    put('shard.yml', "name: pebble\nversion: 1.5.0\n")
    output, passed = run_script('write')
    refute passed
    assert_includes output, 'draw_badge.rb failed'
  end

  private

  def settings(old, new)
    put('scripts/version_references.yml', get('scripts/version_references.yml').sub(old) { new })
  end

  def git(*arguments)
    assert system('git', '-C', @root, *arguments)
  end
end
