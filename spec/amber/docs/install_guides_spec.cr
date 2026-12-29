require "../../spec_helper"

private INSTALL_GUIDES_REPO_ROOT = File.expand_path("../../..", __DIR__)
private INSTALL_GUIDES           = {"docs/beta-installation.md", "docs/getting-started.md", "docs/migration-guide.md"}

# A companion shard's name followed by one of its versions, such as
# `Grant 0.32.5` or `version: "0.44.3"`. The release tooling rewrites Amber's
# version only (scripts/version_references.yml), so these would go stale.
private INSTALL_GUIDES_COMPANION_VERSION = /\b(?:Grant|asset_pipeline|Mica|crystal-mysql)[\s\]]+v?\d+\.\d+\.\d+|version: "\d+\.\d+\.\d+"/i

# Links to the steps one release introduced, which stay as that release wrote them.
private INSTALL_GUIDES_PAST_STEPS = {
  "RELEASE_NOTES_V2_BETA23.md#mysql-apps",
  "RELEASE_NOTES_V2_BETA25.md#apps-with-grant",
}

private INSTALL_GUIDES_NOTES_LINK = /RELEASE_NOTES_V2_(?:BETA|RC)\d+(?:_\d+)*\.md(?:#[\w-]+)?/

private def install_guides_notes_file(version : String) : String
  release = version.match!(/\A2\.0\.0-(beta|rc)\.(\d+(?:\.\d+)*)\z/)
  "RELEASE_NOTES_V2_#{release[1].upcase}#{release[2].tr(".", "_")}.md"
end

describe "installation, getting started and migration guides" do
  it "name no version of a companion shard" do
    INSTALL_GUIDES.each do |path|
      guide = File.read(File.join(INSTALL_GUIDES_REPO_ROOT, path))

      guide.scan(INSTALL_GUIDES_COMPANION_VERSION).map { |match| "#{path}: #{match[0]}" }.should be_empty
    end
  end

  it "link one release's notes only for the steps that release introduced" do
    INSTALL_GUIDES.each do |path|
      guide = File.read(File.join(INSTALL_GUIDES_REPO_ROOT, path))
      list_of_links = guide.scan(INSTALL_GUIDES_NOTES_LINK).map(&.[0])

      list_of_links.reject { |link| INSTALL_GUIDES_PAST_STEPS.includes?(link) }.should be_empty
    end
  end

  it "recognizes the complete notes filename and anchor for each prerelease" do
    {"2.0.0-beta.26" => "BETA26", "2.0.0-beta.26.1" => "BETA26_1", "2.0.0-rc.1" => "RC1"}.each do |version, suffix|
      file = "RELEASE_NOTES_V2_#{suffix}.md"
      install_guides_notes_file(version).should eq(file)
      link = "#{file}#apps-with-grant-or-asset_pipeline"
      link.match!(INSTALL_GUIDES_NOTES_LINK)[0].should eq(link)
    end
  end

  # The guides send readers to this section of the newest release's notes.
  it "find the companion section in the current release's notes" do
    notes = File.read(File.join(INSTALL_GUIDES_REPO_ROOT, install_guides_notes_file(Amber::VERSION)))

    notes.lines.should contain("### Apps with Grant or asset_pipeline")
  end
end
