# frozen_string_literal: true

# Keeps a checkout small: Minecart installs a shard with `git checkout`, so every app that uses Amber
# gets every file this repository tracks (docs/decisions/0079-raw-benchmark-results-live-in-a-release-archive.md).
#
#   ruby scripts/check_checkout_size.rb            # counts the tracked files
#   ruby scripts/check_checkout_size.rb BASE       # also adds up the files that HEAD adds to commit BASE
#
# Exit 0: both are under their limit. Exit 1: one is not. Exit 2: Git could not answer.
require "open3"

class CheckCheckoutSize
  FILE_LIMIT = 5_000
  ADDED_BYTES_LIMIT = 20_000_000
  LARGEST_SHOWN = 5
  ADVICE = <<~TEXT
    Put large results in an archive on a GitHub release and commit its SHA-256 instead of the files.
    benchmarks/digitalocean/round28/harness/README.md, "Where the results live", shows how, with the scripts
    that pack, check and fetch such an archive.
  TEXT
  class GitError < StandardError; end

  def initialize(root, base = nil)
    @root = root
    @base = base
  end

  # One line for each limit that is reached; empty when the checkout is small enough.
  def problems
    [file_count_problem, (added_bytes_problem if @base)].compact
  end

  def file_count
    @file_count ||= git("ls-files", "-z").count("\0")
  end

  # path => size in bytes, for every file HEAD has and BASE does not. A renamed file is not an added one.
  def added_files
    @added_files ||= begin
      paths = git("diff", "--find-renames", "--diff-filter=A", "--name-only", "-z", @base, "HEAD", "--").split("\0")
      sizes = git("ls-tree", "-r", "-l", "-z", "--full-tree", "HEAD").split("\0").to_h do |line|
        details, path = line.split("\t", 2)
        [path, details.split.last.to_i]
      end
      paths.to_h { |path| [path, sizes.fetch(path)] }
    end
  end

  private

  def file_count_problem
    return if file_count < FILE_LIMIT

    "#{file_count} tracked files; the limit is #{FILE_LIMIT - 1}."
  end

  def added_bytes_problem
    total = added_files.values.sum
    return if total < ADDED_BYTES_LIMIT

    largest = added_files.max_by(LARGEST_SHOWN) { |_, bytes| bytes }.map { |path, bytes| "\n  #{bytes} #{path}" }
    "The added files total #{total} bytes; the limit is #{ADDED_BYTES_LIMIT - 1}. The largest:#{largest.join}"
  end

  def git(*arguments)
    output, error, status = Open3.capture3("git", "-C", @root, *arguments, binmode: true)
    raise GitError, "git #{arguments.first}: #{error.strip}" unless status.success?

    output
  end
end

if $PROGRAM_NAME == __FILE__
  abort "usage: check_checkout_size.rb [BASE]" if ARGV.size > 1 || ARGV[0]&.start_with?("-") || ARGV[0] == ""
  begin
    check = CheckCheckoutSize.new(Dir.pwd, ARGV[0])
    problems = check.problems
  rescue CheckCheckoutSize::GitError => error
    warn error.message
    exit 2
  end
  abort "#{problems.join("\n")}\n\n#{CheckCheckoutSize::ADVICE}" unless problems.empty?
  added = ARGV[0] ? ", #{check.added_files.values.sum} bytes in added files" : ""
  puts "#{check.file_count} tracked files#{added}"
end
