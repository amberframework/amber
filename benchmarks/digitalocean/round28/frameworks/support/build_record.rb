# frozen_string_literal: true

# Writes OUT_DIR/build.json after a framework build (INTERFACE.md):
#   ruby build_record.rb OUT_DIR NAME "BUILD COMMAND" TOOL=VERSION [TOOL=VERSION ...]
# Records the tarball's sha256 and size, the toolchain versions, the build command, the git
# commit of the sources and the build host.

require "digest"
require "json"
require "open3"
require "time"

out_dir, name, command, *list_of_versions = ARGV
abort "usage: build_record.rb OUT_DIR NAME COMMAND TOOL=VERSION..." unless out_dir && name && command

tarball = File.join(out_dir, "#{name}.tar.gz")
abort "missing #{tarball}" unless File.file?(tarball)

commit, git_status = Open3.capture2("git", "-C", __dir__, "rev-parse", "HEAD", err: File::NULL)
commit = ENV.fetch("R28_SOURCE_COMMIT", "") if commit.strip.empty? # sources copied without .git
dirty, = Open3.capture2("git", "-C", __dir__, "status", "--porcelain", "--", File.expand_path("..", __dir__), err: File::NULL)
record = {
  "name" => name,
  "tarball" => File.basename(tarball),
  "tarball_sha256" => Digest::SHA256.file(tarball).hexdigest,
  "tarball_bytes" => File.size(tarball),
  "toolchain" => list_of_versions.map { |pair| pair.split("=", 2) }.to_h,
  "build_command" => command,
  "source_commit" => commit.strip.empty? ? nil : commit.strip,
  "source_tree_clean" => git_status.success? ? dirty.strip.empty? : nil,
  "built_at" => Time.now.utc.iso8601,
  "build_host" => `uname -srm`.strip,
}
File.write(File.join(out_dir, "build.json"), JSON.pretty_generate(record) + "\n")
puts JSON.pretty_generate(record)
