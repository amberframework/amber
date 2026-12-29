require "file_utils"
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

  {
    {"2.0.0-beta.26", "2.0.0-beta.26.1"},
    {"2.0.0-beta.26.1", "2.0.0-beta.27"},
    {"2.0.0-rc.1", "2.0.0"},
  }.each do |(old_version, new_version)|
    it "moves the whole version from #{old_version} to #{new_version}" do
      script = File.expand_path("../../docs/brand/source/readme_versions.rb", __DIR__)
      directory = File.tempname("readme-version")
      Dir.mkdir(directory)
      begin
        File.write(File.join(directory, "shard.yml"), "version: #{new_version}\n")
        File.write(File.join(directory, "README.md"), "Amber #{old_version}. Measured on beta.17.\n    version: #{old_version}\n")
        output = IO::Memory.new

        status = Process.run("ruby", [script], chdir: directory, output: output, error: output)

        output.to_s.should eq("README.md names Amber #{new_version}\n")
        status.success?.should be_true
        File.read(File.join(directory, "README.md")).should eq("Amber #{new_version}. Measured on beta.17.\n    version: #{new_version}\n")
      ensure
        FileUtils.rm_rf(directory)
      end
    end
  end
end
