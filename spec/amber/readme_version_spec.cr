require "yaml"
require "../spec_helper"

# README.md names the current Amber version in its beta notice and its install
# example. shard.yml is the one source of that number;
# docs/brand/source/readme_versions.rb copies it into README.md.
describe "README.md" do
  it "names only the version in shard.yml" do
    repository_path = File.expand_path("../..", __DIR__)
    current_version = YAML.parse(File.read(File.join(repository_path, "shard.yml")))["version"].as_s
    readme = File.read(File.join(repository_path, "README.md"))

    list_of_named_versions = readme.scan(/\b2\.\d+\.\d+(?:-(?:alpha|beta|rc)(?:\.\d+)+)?\b/).map(&.[0]).uniq!

    list_of_named_versions.should eq([current_version])
  end
end
