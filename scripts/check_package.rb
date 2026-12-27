# frozen_string_literal: true

# Run from a clean source checkout with the path of this dependency in a consumer's lib.
require "digest/sha1"
require "open3"

abort "usage: ruby scripts/check_package.rb INSTALLED_DIRECTORY" unless ARGV.size == 1
installed = File.realpath(ARGV.first)
source = File.expand_path("..", __dir__)
roots = %w[benchmarks examples fixtures spec scripts .github]
rule = File.join(source, ".minecart-exclude")
abort "package rule mismatch" unless File.file?(rule) && !File.symlink?(rule) && File.readlines(rule, chomp: true) == roots
roots.each do |root|
  path = File.join(installed, root)
  abort "development root installed" if File.exist?(path) || File.symlink?(path)
end

entries, status = Open3.capture2("git", "-C", source, "ls-tree", "-rz", "HEAD")
abort "cannot read source tree" unless status.success?
count = 0
bytes = 0
entries.split("\0").each do |entry|
  metadata, relative = entry.split("\t", 2)
  next if roots.include?(relative.split("/", 2).first)

  mode, type, expected = metadata.split
  path = File.join(installed, relative)
  abort "runtime file mismatch" unless type == "blob" && (File.symlink?(path) || File.file?(path))
  if File.symlink?(path)
    actual_mode = "120000"
    content = File.readlink(path).b
  else
    actual_mode = File.stat(path).mode & 0o100 == 0 ? "100644" : "100755"
    content = File.binread(path)
  end
  actual = Digest::SHA1.hexdigest("blob #{content.bytesize}\0".b + content)
  abort "runtime file mismatch" unless actual == expected && actual_mode == mode

  count += 1
  bytes += content.bytesize
end
abort "runtime file mismatch" if count.zero?
puts "#{count} retained files match Git (#{bytes} bytes)"
