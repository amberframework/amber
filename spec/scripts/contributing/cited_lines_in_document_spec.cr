require "spec"
require "file_utils"
require "../../../scripts/contributing/cited_lines_in_document"

# A checkout with one 3-line source file and one 2-line spec, removed after each example.
private def with_checkout(& : String ->) : Nil
  root = File.join(Dir.tempdir, "cited-lines-#{Random::Secure.hex(6)}")
  Dir.mkdir_p(File.join(root, "src/amber"))
  Dir.mkdir_p(File.join(root, "spec/amber"))
  File.write(File.join(root, "src/amber/example.cr"), "line one\nline two\nline three\n")
  File.write(File.join(root, "spec/amber/example_spec.cr"), "line one\nline two")
  begin
    yield root
  ensure
    FileUtils.rm_rf(root)
  end
end

private def problems_in(document : String) : Array(String)
  list_of_problems = [] of String
  with_checkout { |root| list_of_problems = Contributing::CitedLinesInDocument.new(document, root).list_of_problems }
  list_of_problems
end

describe Contributing::CitedLinesInDocument do
  context "at the boundary: the first and the last line of a file" do
    it "accepts line 1 and the last line, with or without a final newline" do
      problems_in("See `src/amber/example.cr:1` and src/amber/example.cr:3 and spec/amber/example_spec.cr:2.").should be_empty
    end

    it "accepts a range and a comma list that end on the last line" do
      problems_in("| x | src/amber/example.cr:1-3 | src/amber/example.cr:1,2-3 |").should be_empty
    end
  end

  context "just past the boundary: one line past the end, and line 0" do
    it "names the file's line count for a line one past its end" do
      problems_in("src/amber/example.cr:4").should eq ["src/amber/example.cr:4: the file has 3 lines"]
    end

    it "names a range whose end is one past the file's end" do
      problems_in("spec/amber/example_spec.cr:1-3").should eq ["spec/amber/example_spec.cr:1-3: the file has 2 lines"]
    end

    it "names the bad element of a comma list" do
      problems_in("src/amber/example.cr:2,4").should eq ["src/amber/example.cr:4: the file has 3 lines"]
    end

    it "refuses line 0" do
      problems_in("src/amber/example.cr:0").should eq ["src/amber/example.cr:0: line numbers start at 1"]
    end

    it "refuses a range that ends before it starts" do
      problems_in("src/amber/example.cr:3-2").should eq ["src/amber/example.cr:3-2: the range ends before it starts"]
    end

    it "refuses a line number past UInt32::MAX" do
      problems_in("src/amber/example.cr:4294967296").should eq ["src/amber/example.cr:4294967296: the line number is larger than any file holds"]
    end
  end

  context "when the cited file is missing" do
    it "names a file that is not in the checkout" do
      problems_in("src/amber/gone.cr:1").should eq ["src/amber/gone.cr:1: no such file at this commit"]
    end

    it "refuses a path that climbs out of the repository" do
      problems_in("docs/../../etc/passwd.md:1").should eq ["docs/../../etc/passwd.md:1: the path leaves the repository"]
    end
  end

  context "text that is not an Amber citation" do
    it "leaves Crystal stdlib paths, paths inside other paths and bare paths alone" do
      problems_in("stdlib `src/http/common.cr:44`, lib/x/src/amber/a.cr:9, src/amber/example.cr with no line").should be_empty
    end

    it "reports a repeated citation once" do
      problems_in("src/amber/example.cr:9 and again src/amber/example.cr:9").should eq ["src/amber/example.cr:9: the file has 3 lines"]
    end

    it "gives no problem for an empty document" do
      problems_in("").should be_empty
    end
  end
end
