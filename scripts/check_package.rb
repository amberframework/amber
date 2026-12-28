# frozen_string_literal: true

# ruby scripts/check_package.rb INSTALLED_DIRECTORY
#
# Compares an installed copy of this package (an app's lib/ folder) with the
# commit checked out here. The copy must hold every file of the commit outside
# the folders that .minecart-exclude names, and nothing else.
require 'digest/sha1'
require 'open3'

ROOTS = %w[benchmarks examples fixtures spec scripts .github].freeze
RULE = '.minecart-exclude'

def read_git(*arguments)
  output, status = Open3.capture2('git', '-C', File.expand_path('..', __dir__), *arguments, binmode: true)
  abort "cannot read this commit: git #{arguments.first} failed" unless status.success?
  output
end

# path => [mode, object id], for every file of the commit
def committed_files
  read_git('ls-tree', '-r', '-z', 'HEAD').split("\0").to_h do |entry|
    details, path = entry.split("\t", 2)
    mode, _type, id = details.split(' ')
    [path, [mode, id]]
  end
end

# The same table for an installed copy. A link is read as a link, never followed.
def installed_files(directory, prefix = ''.b, found = {})
  Dir.children(directory).map(&:b).sort.each do |name|
    path = prefix + name
    abort "development root installed: #{path}" if prefix.empty? && ROOTS.include?(name)

    place = File.join(directory.b, name)
    stat = File.lstat(place)
    if stat.directory?
      installed_files(place, "#{path}/".b, found)
      # Git keeps no empty folder, so one is an addition.
      found[path] = ['folder', nil] if Dir.empty?(place)
    elsif stat.symlink?
      target = File.readlink(place).b
      # The installer links lib to the app's lib folder.
      found[path] = ['120000', git_id(target)] unless path == 'lib' && target == '..'
    elsif stat.file?
      found[path] = [(stat.mode & 0o100).zero? ? '100644' : '100755', git_id(File.binread(place))]
    else
      found[path] = [stat.ftype, nil]
    end
  end
  found
rescue SystemCallError => e
  abort "cannot read the installed copy: #{e.message}"
end

def git_id(content)
  Digest::SHA1.hexdigest("blob #{content.bytesize}\0".b + content)
end

directory = ARGV.first
abort 'usage: ruby scripts/check_package.rb INSTALLED_DIRECTORY' unless ARGV.size == 1 && File.directory?(directory)

committed = committed_files
mode, id = committed[RULE]
abort 'package rule mismatch' unless mode == '100644' && read_git('cat-file', 'blob', id) == "#{ROOTS.join("\n")}\n"

expected = committed.reject { |path, _| ROOTS.include?(path.split('/', 2).first) }
installed = installed_files(File.realpath(directory))
(expected.keys | installed.keys).sort.each do |path|
  next if expected[path] == installed[path]

  problem = installed.key?(path) ? (expected.key?(path) ? 'changed' : 'extra') : 'missing'
  abort "runtime file mismatch: #{path} is #{problem}"
end
puts "#{expected.size} retained files match Git"
