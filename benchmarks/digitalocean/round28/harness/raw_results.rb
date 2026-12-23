# frozen_string_literal: true

# The Round 28 raw results outside Git: which files they are, and the files that name them.
# pack_raw_results.rb makes the archive; fetch_raw_results.rb downloads, checks and unpacks it.
#
# raw_results.lock.json   the archive's download URL, size and SHA-256, and the commit it was made from
# raw_results.sha256.gz   the SHA-256 and path of every file in it, in `shasum -a 256` form
require "digest"
require "json"
require "zlib"

module RawResults
  class Error < StandardError; end

  ROUND28 = File.expand_path("..", __dir__)
  LOCK_PATH = File.join(__dir__, "raw_results.lock.json")
  MANIFEST_PATH = File.join(__dir__, "raw_results.sha256.gz")
  MANIFEST_LINE = %r{\A([0-9a-f]{64})  ((?!/)[^\\\n]+)\n\z}.freeze
  # In a card folder and in attempts/, Git keeps what a person reads or runs.
  # The .gitignore beside the card folders states the same rule.
  RESULT_FOLDER = %r{\A(?:AC\d+|attempts)/}.freeze
  KEPT_EXTENSIONS = %w[.md .rb .sh .cr].freeze

  module_function

  # Whether the file at this path (relative to round28/) belongs in the archive.
  def raw?(path)
    path.match?(RESULT_FOLDER) && !KEPT_EXTENSIONS.include?(File.extname(path))
  end

  def lock
    JSON.parse(File.read(LOCK_PATH))
  end

  # path => SHA-256, for every file in the archive.
  def manifest
    Zlib::GzipReader.open(MANIFEST_PATH) do |gzip|
      gzip.each_line.to_h do |line|
        sha256, path = line.match(MANIFEST_LINE)&.captures
        unless path && raw?(path) && (path.split("/") & [".", ".."]).empty?
          raise Error, "#{File.basename(MANIFEST_PATH)}: not a raw result line: #{line.inspect}"
        end
        [path, sha256]
      end
    end
  end
end
