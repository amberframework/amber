require "../../spec_helper"

private DECISIONS_DIRECTORY = File.expand_path("../../../docs/decisions", __DIR__)
private RECORD_FILE_NAME    = /\A(\d{4})-.+\.md\z/

# The record numbers that more than one file name in *list_of_file_names*
# uses, each with those file names. Other files, such as README.md, are
# not records.
private def shared_decision_numbers(list_of_file_names : Array(String)) : Hash(String, Array(String))
  files_by_number = {} of String => Array(String)
  list_of_file_names.each do |file_name|
    if match = RECORD_FILE_NAME.match(file_name)
      files_by_number.put_if_absent(match[1]) { [] of String } << file_name
    end
  end
  files_by_number.select { |_, list_of_files| list_of_files.size > 1 }
end

# A reference such as "decision 0014" names one record only while each
# number is used once (#2020).
describe "docs/decisions record numbers" do
  context "at the boundary: two records with consecutive numbers" do
    it "finds no shared number" do
      shared_decision_numbers(["0001-first.md", "0002-second.md", "README.md"]).should be_empty
    end
  end

  context "just past the boundary: two records with the same number" do
    it "names the shared number and both files" do
      shared_decision_numbers(["0001-first.md", "0001-second.md", "0002-third.md"])
        .should eq({"0001" => ["0001-first.md", "0001-second.md"]})
    end
  end

  it "names every file in docs/decisions other than README.md as NNNN-title.md" do
    Dir.children(DECISIONS_DIRECTORY).sort.each do |file_name|
      next if file_name == "README.md"
      {file_name, RECORD_FILE_NAME.matches?(file_name)}.should eq({file_name, true})
    end
  end

  it "gives every record in docs/decisions its own number" do
    shared_decision_numbers(Dir.children(DECISIONS_DIRECTORY).sort).should be_empty
  end

  it "starts each record's title with the number in its file name" do
    Dir.children(DECISIONS_DIRECTORY).sort.each do |file_name|
      match = RECORD_FILE_NAME.match(file_name)
      next unless match
      title = File.read_lines(File.join(DECISIONS_DIRECTORY, file_name)).find(&.starts_with?("# "))
      # "# 0014." is seven characters: the title's number and its period.
      {file_name, title.to_s[0, 7]?}.should eq({file_name, "# #{match[1]}."})
    end
  end
end
