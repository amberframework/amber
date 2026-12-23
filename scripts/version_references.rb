#!/usr/bin/ruby
# frozen_string_literal: true

# Keeps every "current version" this repository publishes equal to one source.
#
#   ruby scripts/version_references.rb check   # CI: exits 1 and names each problem
#   ruby scripts/version_references.rb write   # at a release: updates them all, then checks
#
# Everything specific to a repository is in scripts/version_references.yml,
# which documents its own keys. To adopt the script elsewhere, copy it with
# its test and write that one file. Ruby 2.6 or later, standard library only.
require 'yaml'

class VersionReferences
  SETTINGS_PATH = 'scripts/version_references.yml'
  # A version with any SemVer suffix, read whole: 2.0.0-beta.20, 1.22.0-dev.
  VERSION = /(?<![\d.])\d+(?:\.\d+){2,}(?:-[0-9A-Za-z.-]*[0-9A-Za-z])?(?![0-9A-Za-z]|\.\d)/.freeze
  SERIES = /(?<![\d.])\d+(?:\.\d+)*\.[xX]\b/.freeze
  # What a version-free file may not hold: a version, a series, or a two-part
  # number, unless capitals come right before it (TLS 1.3, HTTP/1.1, TLSv1.3).
  DOTTED_NUMBER = %r{#{VERSION}|#{SERIES}|(?<![\d.]|[A-Z]{2}[ /v])\d+\.\d+}.freeze
  PRERELEASE_WORD = /alpha|beta|rc|preview|pre|dev|incremental/.freeze
  # 1.4.0-beta.2 is not 1.4.0, while 1.4.0-darwin is.
  PRERELEASE = /-#{PRERELEASE_WORD}[-.]?\d+/.freeze
  # What `write` replaces: 1.4.0, 1.4.0-dev, 1.4.0-beta.20.1. The ending of
  # 1.4.0-darwin-arm64.tar.gz may be other text, so `write` stops there.
  REPLACEABLE = /\A[\d.]+(?:-#{PRERELEASE_WORD}(?:[-.]?\d+)*)?\z/.freeze

  LISTS_OF_WORDS = %w[scan version_free history_files history_words].freeze
  LISTS_OF_TEXTS = %w[references allowed_text].freeze
  KNOWN_KEYS = (%w[source previous generated] + LISTS_OF_WORDS + LISTS_OF_TEXTS).freeze

  class SettingsError < StandardError; end

  Problem = Struct.new(:path, :line, :message) do
    def to_s
      "#{[path, line].compact.join(':')}: #{message}"
    end
  end

  def initialize(root)
    @root = root
    @settings = YAML.safe_load(read(SETTINGS_PATH))
    require_valid_settings
  rescue Psych::Exception => e
    raise SettingsError, "#{SETTINGS_PATH}: #{e.message}"
  end

  def current_version
    source = @settings['source']
    versions = versions_at(source)
    return versions.first[0] if versions.size == 1

    raise SettingsError, "#{source['path']}: expected one version at #{source['text'].inspect}, found #{versions.size}"
  end

  # The newest version other than the current one in the `previous` file.
  def previous_version
    previous = @settings['previous']
    return unless previous

    versions = versions_at(previous).map(&:first)
    raise SettingsError, "#{previous['path']}: no version at the `previous` text #{previous['text'].inspect}" if versions.empty?

    versions.find { |version| version != current_version }
  end

  # Every file the check reads.
  def paths
    texts = [@settings['source'], @settings['previous']].compact + declared_references + list('allowed_text')
    ([SETTINGS_PATH] + texts.map { |entry| entry['path'] } + %w[scan version_free history_files].flat_map { |key| expand(key) }).uniq
  end

  def problems
    problems_with(declared_references) + problems_in_version_free_files + undeclared_literals
  end

  # Updates the text references, then runs the generator of each generated
  # group that is out of date. Returns the paths that changed. Writes nothing
  # when a text reference matches more or fewer places than it declares, or
  # shows a version whose ending may be other text.
  def write
    unsafe = list('references').flat_map { |reference| [miscount(reference)].compact + unclear_endings(reference) }
    raise SettingsError, unsafe.join("\n") unless unsafe.empty?

    changed = list('references').select { |reference| write_reference(reference) }.map { |reference| reference['path'] }
    list('generated').each do |group|
      next if problems_with(group['files']).empty?

      command = group['command']
      system(*command, chdir: @root) || raise(SettingsError, "#{command.join(' ')} failed, so its files are out of date")
      changed.concat(group['files'].map { |file| file['path'] })
    end
    changed.uniq
  end

  # Each version the reference's text shows, with the offsets it covers.
  def versions_at(reference)
    matches(read(reference['path']), pattern_for(reference)).map do |match|
      [match[:version], match.begin(:version)...match.end(:version)]
    end
  end

  private

  def require_valid_settings
    require_setting(@settings.is_a?(Hash), 'expected keys and values')
    unknown_keys = @settings.keys - KNOWN_KEYS
    require_setting(unknown_keys.empty?, "unknown keys #{unknown_keys.join(', ')}")
    require_setting(text_entry?(@settings['source']), '`source` needs a path and a text')
    require_setting(@settings['previous'].nil? || text_entry?(@settings['previous']), '`previous` needs a path and a text')
    LISTS_OF_WORDS.each { |key| require_setting(words?(list(key)), "`#{key}` needs a list of strings (quote words such as \"on\")") }
    LISTS_OF_TEXTS.each { |key| require_setting(text_entries?(list(key)), "each `#{key}` entry needs a path and a text") }
    generated_is_valid = list('generated').is_a?(Array) && list('generated').all? do |group|
      group.is_a?(Hash) && words?(group['command']) && text_entries?(group['files'])
    end
    require_setting(generated_is_valid, 'each `generated` entry needs a command list and files with a path and a text')
    counts = declared_references.map { |reference| reference.fetch('count', 1) }
    require_setting(counts.all? { |count| count.is_a?(Integer) && count.positive? }, '`count` needs a whole number above 0, without quotes')
  end

  def require_setting(valid, message)
    raise SettingsError, "#{SETTINGS_PATH}: #{message}" unless valid
  end

  def words?(value)
    value.is_a?(Array) && value.all? { |word| word.is_a?(String) }
  end

  def text_entry?(value)
    value.is_a?(Hash) && words?(value.values_at('path', 'text'))
  end

  def text_entries?(value)
    value.is_a?(Array) && value.all? { |entry| text_entry?(entry) }
  end

  def list(key)
    @settings[key] || []
  end

  def read(path)
    File.read(File.join(@root, path), encoding: 'UTF-8')
  rescue Errno::ENOENT
    raise SettingsError, "#{path}: no such file"
  end

  # `VERSION = ` does not match inside `MIN_OPENSSL_VERSION = `.
  def pattern_for(reference)
    before, after, extra = reference['text'].split('{version}', -1)
    raise SettingsError, "#{reference['path']}: `text` needs exactly one {version}" if after.nil? || extra

    word_start = before.match?(/\A\w/) ? '(?<!\w)' : ''
    /(?<before>#{word_start}#{Regexp.escape(before)})(?<version>#{VERSION})(?<after>#{Regexp.escape(after)})/
  end

  def matches(text, pattern)
    text.to_enum(:scan, pattern).map { Regexp.last_match }
  end

  def line_at(text, offset)
    text[0...offset].count("\n") + 1
  end

  def write_reference(reference)
    text = read(reference['path'])
    updated = text.gsub(pattern_for(reference)) { "#{$~[:before]}#{current_version}#{$~[:after]}" }
    return false if updated == text

    File.binwrite(File.join(@root, reference['path']), updated)
    true
  end

  def declared_references
    list('references') + list('generated').flat_map { |group| group['files'] }
  end

  def miscount(reference)
    expected = reference.fetch('count', 1)
    found = versions_at(reference).size
    return if found == expected

    Problem.new(reference['path'], nil, "the declared text #{reference['text'].inspect} is here #{found} times, expected #{expected}")
  end

  def unclear_endings(reference)
    path = reference['path']
    known = [current_version, previous_version]
    unclear = versions_at(reference).reject { |version, _| version.match?(REPLACEABLE) || known.include?(version) }
    unclear.map do |version, offsets|
      Problem.new(path, line_at(read(path), offsets.begin),
                  "`write` cannot tell where the version ends in #{version}. If the ending is other text, put it after " \
                  '{version} in the reference; if it belongs to the version, update this line by hand')
    end
  end

  def problems_with(references)
    references.flat_map do |reference|
      path = reference['path']
      stale = versions_at(reference).reject { |version, _| version == current_version }.map do |version, offsets|
        Problem.new(path, line_at(read(path), offsets.begin),
                    "shows #{version}, the current version is #{current_version}; run `ruby scripts/version_references.rb write`")
      end
      [miscount(reference)].compact + stale
    end
  end

  def problems_in_version_free_files
    expand('version_free').flat_map do |path|
      problems_at(path, DOTTED_NUMBER, allowed_offsets(path)) do |number|
        "names #{number}; say \"the latest release\", or add the sentence to `allowed_text` if this is not our version"
      end
    end
  end

  def undeclared_literals
    (expand('scan') - expand('history_files') - expand('version_free')).flat_map do |path|
      text = read(path)
      next [] if !text.valid_encoding? || text.include?("\0")

      problems_at(path, literal_pattern, declared_offsets(path) + allowed_offsets(path) + history_offsets(text)) do |version|
        "#{version} is typed here by hand. If it means our current release, add it to `references` (reword a series " \
          'such as 1.4.x). If it belongs to another project or records a past release, add its sentence to `allowed_text`'
      end
    end
  end

  def problems_at(path, pattern, accounted_for)
    text = read(path)
    found = matches(text, pattern).reject { |match| accounted_for.any? { |offsets| offsets.cover?(match.begin(0)) } }
    found.map { |match| Problem.new(path, line_at(text, match.begin(0)), yield(match[0])) }
  end

  # In a git checkout only tracked files count, so `crystal docs` output in
  # docs/ is left out.
  def expand(key)
    list(key).flat_map do |glob|
      paths = Dir.glob(glob, base: @root).select { |path| File.file?(File.join(@root, path)) }
      paths &= tracked_paths if tracked_paths
      raise SettingsError, "#{SETTINGS_PATH}: `#{key}` entry #{glob} matches no file (a new file counts after `git add`)" if paths.empty?

      paths
    end.uniq.sort
  end

  def tracked_paths
    return unless File.exist?(File.join(@root, '.git'))

    @tracked_paths ||= begin
      output = IO.popen(['git', '-C', @root, 'ls-files', '-z'], external_encoding: 'UTF-8', &:read)
      raise SettingsError, 'git ls-files failed' unless $?.success?

      output.split("\0")
    end
  end

  # The current and the previous version, and their series ("0.10.x").
  def literal_pattern
    @literal_pattern ||= begin
      versions = [current_version, previous_version].compact
      series = versions.map { |version| "#{version[/\A\d+\.\d+/]}.x" }
      /(?<![\d.])(?:#{Regexp.union(versions + series)})(?!\w|\.\d|#{PRERELEASE})/
    end
  end

  def declared_offsets(path)
    declared_references.select { |reference| reference['path'] == path }.flat_map do |reference|
      versions_at(reference).map(&:last)
    end
  end

  def allowed_offsets(path)
    list('allowed_text').select { |entry| entry['path'] == path }.flat_map do |entry|
      found = matches(read(path), Regexp.new(Regexp.escape(entry['text'])))
      raise SettingsError, "#{path}: the `allowed_text` #{entry['text'].inspect} is missing" if found.empty?

      found.map { |match| match.begin(0)...match.end(0) }
    end
  end

  # Versions right after a history word: since 1.3.9, since version `1.3.x`.
  def history_offsets(text)
    words = Regexp.union(list('history_words')).source
    after_a_word = /\b(?:#{words})\s+(?:version\s+)?[`*]{0,2}v?(?<version>#{VERSION}|#{SERIES})/i
    matches(text, after_a_word).map { |match| match.begin(:version)...match.end(:version) }
  end
end

if $PROGRAM_NAME == __FILE__
  command = ARGV.first
  abort 'usage: ruby scripts/version_references.rb check|write' unless ARGV.size == 1 && %w[check write].include?(command)

  begin
    version_references = VersionReferences.new(File.expand_path('..', __dir__))
    version_references.write.each { |path| puts "updated #{path}" } if command == 'write'
    problems = version_references.problems
    abort((problems.map(&:to_s) << "#{problems.size} version reference problem(s)").join("\n")) unless problems.empty?

    puts "Every version reference agrees with #{version_references.current_version} " \
         "(previous version: #{version_references.previous_version || 'none declared'})."
  rescue VersionReferences::SettingsError => e
    abort e.message
  end
end
