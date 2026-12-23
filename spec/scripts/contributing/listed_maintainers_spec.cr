require "spec"
require "../../../scripts/contributing/listed_maintainers"

describe Contributing::ListedMaintainers do
  it "reads the login that starts each table row" do
    text = "# Maintainers\n\n| GitHub account | Role |\n|---|---|\n| @crimson-knight | Project lead |\n| @second | Maintainer |\n"
    Contributing::ListedMaintainers.new(text).list_of_logins.should eq ["crimson-knight", "second"]
  end

  it "ignores mentions outside the table's first column" do
    Contributing::ListedMaintainers.new("Ask @someone.\n| Role | @not-first |\n").list_of_logins.should be_empty
  end

  it "reads the repository's own MAINTAINERS.md" do
    path = File.expand_path("../../../MAINTAINERS.md", __DIR__)
    Contributing::ListedMaintainers.new(File.read(path)).list_of_logins.should_not be_empty
  end
end
