#!/usr/bin/ruby
# Writes the version in shard.yml into README.md, so a release changes one number.
# Run from the repository root:  ruby docs/brand/source/readme_versions.rb
# The speed note names the version that was measured. It is written with a
# non-breaking hyphen (2.0.0&#8209;beta.17), so this script leaves it alone.
# spec/amber/readme_version_spec.cr fails when README.md and shard.yml differ.
require 'yaml'

version = YAML.safe_load(File.read('shard.yml')).fetch('version')
readme = File.read('README.md')
File.write('README.md', readme.gsub(/\b2\.\d+\.\d+-(?:alpha|beta|rc)\.\d+\b/, version))
puts "README.md names Amber #{version}"
