#!/usr/bin/ruby
# frozen_string_literal: true

# Makes the archive of Round 28's raw results from a commit that still holds them, and writes
# raw_results.lock.json and raw_results.sha256.gz beside this script.
#
#   /usr/bin/ruby pack_raw_results.rb COMMIT OUT_DIR
#
# The same commit gives the same bytes: entries come from Git's objects in path order, each with the
# commit's time, owner 0 and Git's file mode, in a ustar archive compressed by zlib at level 9. The lock
# records the zlib version, and the SHA-256 of the tar file before compression, which no zlib changes.
require "fileutils"
require "open3"
require "rubygems/package"
require_relative "raw_results"

class PackRawResults
  ARCHIVE_NAME = "round28-raw-results.tar.gz"
  FOLDER = "benchmarks/digitalocean/round28"
  RELEASE = "https://github.com/amberframework/amber/releases/download/benchmark-data-round28"
  TAR_BLOCK = 512

  def initialize(commit, out_dir)
    @commit = git("rev-parse", "--verify", "#{commit}^{commit}").strip
    @tree = git("rev-parse", "--verify", "#{@commit}:#{FOLDER}").strip
    @time = Integer(git("log", "-1", "--format=%ct", @commit).strip)
    @archive_path = File.join(out_dir, ARCHIVE_NAME)
    @tar_sha256 = Digest::SHA256.new
    @file_bytes = 0
  end

  def perform
    entries = raw_entries
    raise RawResults::Error, "#{@commit} holds no raw results in #{FOLDER}" if entries.empty?

    FileUtils.mkdir_p(File.dirname(@archive_path))
    lines = write_archive(entries)
    write_gzip(RawResults::MANIFEST_PATH) { |gzip| gzip.write(lines.join) }
    File.write(RawResults::LOCK_PATH, JSON.pretty_generate(lock(entries.size)) + "\n")
  end

  private

  def git(*arguments)
    output, error, status = Open3.capture3("git", "-C", RawResults::ROUND28, *arguments, binmode: true)
    raise RawResults::Error, "git #{arguments.first}: #{error.strip}" unless status.success?

    output
  end

  # [path relative to round28/, file mode, Git object], sorted by the path's bytes.
  def raw_entries
    listing = git("ls-tree", "-r", "-z", "--full-tree", @tree)
    entries = listing.split("\0").map do |line|
      mode, _type, object, path = line.split(/[ \t]/, 4)
      [path, mode, object]
    end
    entries = entries.select { |path, _, _| RawResults.raw?(path) }
    odd = entries.reject { |_, mode, _| mode.start_with?("100") }
    raise RawResults::Error, "not a regular file: #{odd.first.first}" unless odd.empty?

    entries.sort
  end

  def write_archive(entries)
    write_gzip(@archive_path) do |gzip|
      Open3.popen2("git", "-C", RawResults::ROUND28, "cat-file", "--batch") do |requests, blobs, _|
        [requests, blobs].each(&:binmode)
        lines = entries.map do |path, mode, object|
          requests.puts(object)
          requests.flush
          contents = read_blob(blobs, object)
          write_tar(gzip, header(path, mode, contents.bytesize), contents)
          "#{Digest::SHA256.hexdigest(contents)}  #{path}\n"
        end
        write_tar(gzip, "\0" * TAR_BLOCK * 2)
        lines
      end
    end
  end

  def read_blob(blobs, object)
    size = blobs.gets.to_s[/\A#{object} blob (\d+)\n\z/, 1]
    raise RawResults::Error, "git cat-file: no blob #{object}" unless size

    contents = blobs.read(size.to_i)
    blobs.read(1)
    @file_bytes += contents.bytesize
    contents
  end

  def header(path, mode, size)
    name, prefix = Gem::Package::TarWriter.new(nil).split_name(path)
    Gem::Package::TarHeader.new(name: name, prefix: prefix, mode: mode.to_i(8) & 0o777, size: size, mtime: @time,
                                uid: 0, gid: 0, uname: "root", gname: "root").to_s
  end

  def write_tar(gzip, *parts)
    parts.each do |part|
      padded = part + "\0" * (-part.bytesize % TAR_BLOCK)
      @tar_sha256 << padded
      gzip.write(padded)
    end
  end

  def write_gzip(path)
    Zlib::GzipWriter.open(path, Zlib::BEST_COMPRESSION) do |gzip|
      gzip.mtime = @time
      yield gzip
    end
  end

  def lock(file_count)
    {
      "url" => "#{RELEASE}/#{ARCHIVE_NAME}",
      "sha256" => Digest::SHA256.file(@archive_path).hexdigest,
      "bytes" => File.size(@archive_path),
      "tar_sha256" => @tar_sha256.hexdigest,
      "zlib_version" => Zlib.zlib_version,
      "files" => file_count,
      "file_bytes" => @file_bytes,
      "source_commit" => @commit,
      "source_tree" => @tree
    }
  end
end

if $PROGRAM_NAME == __FILE__
  abort "usage: pack_raw_results.rb COMMIT OUT_DIR" unless ARGV.size == 2
  begin
    PackRawResults.new(ARGV[0], File.expand_path(ARGV[1])).perform
  rescue RawResults::Error, SystemCallError => error
    abort error.message
  end
  puts File.read(RawResults::LOCK_PATH)
end
