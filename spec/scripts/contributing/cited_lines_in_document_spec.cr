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

  context "a link whose label is a citation" do
    it "accepts an anchor on the label's line and a title found on that line" do
      problems_in(%([src/amber/example.cr:2](../src/amber/example.cr#L2 "line two"))).should be_empty
    end

    it "accepts a range label in backticks whose anchor names the range's two ends" do
      problems_in(%([`src/amber/example.cr:2-3`](../src/amber/example.cr#L2-L3))).should be_empty
    end

    it "accepts the last line of a file with no final newline" do
      problems_in(%([spec/amber/example_spec.cr:2](../spec/amber/example_spec.cr#L2 "line two"))).should be_empty
    end

    it "names an anchor one line past the label" do
      problems_in(%([src/amber/example.cr:2](../src/amber/example.cr#L3 "line two"))).should eq [
        "src/amber/example.cr:2: the link's anchor #L3 names other lines",
      ]
    end

    it "names an anchor one line before the label" do
      problems_in(%([src/amber/example.cr:2](../src/amber/example.cr#L1))).should eq [
        "src/amber/example.cr:2: the link's anchor #L1 names other lines",
      ]
    end

    it "names a title that is not on the cited line" do
      problems_in(%([src/amber/example.cr:1](../src/amber/example.cr#L1 "line two"))).should eq [
        %(src/amber/example.cr:1: the link's title "line two" is not on that line),
      ]
    end

    it "reports only the line count for a label past the file's end" do
      problems_in(%([src/amber/example.cr:4](../src/amber/example.cr#L4 "line four"))).should eq [
        "src/amber/example.cr:4: the file has 3 lines",
      ]
    end

    it "leaves a link with no anchor to the line check alone" do
      problems_in(%([src/amber/example.cr:2](../src/amber/example.cr))).should be_empty
    end
  end

  context "a short name.cr:N cite, checked against the full path in its row or paragraph" do
    it "accepts the last line of the file the row names, as one line, a range and a comma list" do
      problems_in("| x | `src/amber/example.cr:1` | `example.cr:3`, example.cr:2-3, example.cr:1,3 |").should be_empty
    end

    it "names the file's line count for a short cite one line past its end" do
      problems_in("| x | `src/amber/example.cr:1` | `example.cr:4` |").should eq ["src/amber/example.cr:4: the file has 3 lines"]
    end

    it "resolves a short cite against a full path written after it, or with no line" do
      problems_in("| `example.cr:4` | src/amber/example.cr |").should eq ["src/amber/example.cr:4: the file has 3 lines"]
    end

    it "resolves a short cite against a full path on an earlier line of its paragraph" do
      problems_in("The checker reads src/amber/example.cr\nand then example.cr:4.").should eq ["src/amber/example.cr:4: the file has 3 lines"]
    end

    it "resolves a short cite when its row names the same full path twice" do
      problems_in("| src/amber/example.cr:1, src/amber/example.cr | example.cr:4 |").should eq ["src/amber/example.cr:4: the file has 3 lines"]
    end

    it "refuses a short cite whose row names two different files of its name" do
      problems_in("| src/amber/example.cr, <stdlib>/example.cr | example.cr:3 |").should eq [
        "example.cr:3: the short cite matches more than one file in its row or paragraph " \
        "(src/amber/example.cr, <stdlib>/example.cr); write its full path",
      ]
    end

    it "names a short cite whose name matches no full path in its row" do
      problems_in("| x | src/amber/other.cr | `example.cr:1` |").should eq ["example.cr:1: names no file in its row or paragraph"]
    end

    it "keeps each table row apart from the row above it" do
      problems_in("| x | src/amber/example.cr:1 |\n| y | example.cr:1 |").should eq ["example.cr:1: names no file in its row or paragraph"]
    end

    it "keeps each paragraph apart from the one before the blank line" do
      problems_in("See src/amber/example.cr:1.\n\nThen example.cr:1.").should eq ["example.cr:1: names no file in its row or paragraph"]
    end

    it "checks no lines of a short cite whose row names it under the stdlib or a shard" do
      problems_in("| `<stdlib>/socket/address.cr:229` (address.cr:999), lib/mica/src/mica/a.cr | a.cr:999 |").should be_empty
    end

    it "reads no short cite inside a longer name" do
      problems_in("| x | my-example.cr:9, my.example.cr:9, example.crx:9 |").should be_empty
    end

    it "reports a short cite and the full cite it resolves to once" do
      problems_in("| src/amber/example.cr:4 | example.cr:4 |").should eq ["src/amber/example.cr:4: the file has 3 lines"]
    end
  end

  context "a range label and its anchor's two ends" do
    it "accepts an anchor naming both ends of the label's range" do
      problems_in(%([src/amber/example.cr:2-3](../src/amber/example.cr#L2-L3 "line two"))).should be_empty
    end

    it "accepts a one-line range written as a one-line anchor" do
      problems_in(%([src/amber/example.cr:2-2](../src/amber/example.cr#L2))).should be_empty
    end

    it "names an anchor whose range ends one line past the label's" do
      problems_in(%([src/amber/example.cr:1-2](../src/amber/example.cr#L1-L3))).should eq [
        "src/amber/example.cr:1-2: the link's anchor #L1-L3 names other lines",
      ]
    end

    it "names an anchor whose range ends one line before the label's" do
      problems_in(%([src/amber/example.cr:1-3](../src/amber/example.cr#L1-L2))).should eq [
        "src/amber/example.cr:1-3: the link's anchor #L1-L2 names other lines",
      ]
    end

    it "names a one-line anchor on a range label" do
      problems_in(%([`src/amber/example.cr:2-3`](../src/amber/example.cr#L2))).should eq [
        "src/amber/example.cr:2-3: the link's anchor #L2 names other lines",
      ]
    end

    it "names a range anchor on a one-line label" do
      problems_in(%([src/amber/example.cr:2](../src/amber/example.cr#L2-L3))).should eq [
        "src/amber/example.cr:2: the link's anchor #L2-L3 names other lines",
      ]
    end
  end

  context "the file a cite link's target names" do
    it "accepts a relative path and a GitHub URL to the label's file, with a query before the anchor" do
      problems_in(<<-MARKDOWN).should be_empty
        [src/amber/example.cr:2](../src/amber/example.cr#L2)
        [src/amber/example.cr:3](src/amber/example.cr#L3)
        [src/amber/example.cr:1](https://github.com/amberframework/amber/blob/0123abc/src/amber/example.cr?plain=1#L1)
        MARKDOWN
    end

    it "names a target in another file" do
      problems_in(%([src/amber/example.cr:2](../src/amber/other.cr#L2))).should eq [
        "src/amber/example.cr:2: the link's target ../src/amber/other.cr#L2 names another file",
      ]
    end

    it "names a target whose path only ends with the label's text" do
      problems_in(%([src/amber/example.cr:2](../lib/othersrc/amber/example.cr#L2))).should eq [
        "src/amber/example.cr:2: the link's target ../lib/othersrc/amber/example.cr#L2 names another file",
      ]
    end

    it "names a target with no file, an anchor in this document" do
      problems_in(%([src/amber/example.cr:2](#L2))).should eq [
        "src/amber/example.cr:2: the link's target #L2 names another file",
      ]
    end
  end

  context "a cite link the checker cannot read" do
    unreadable_link = %(src/amber/example.cr:2: the link's target or title cannot be read (write the title in double quotes, holding no " or \\))

    it "reports a title in single quotes" do
      problems_in(%([src/amber/example.cr:2](../src/amber/example.cr#L2 'line two'))).should eq [unreadable_link]
    end

    it "reports a title in parentheses" do
      problems_in(%([src/amber/example.cr:2](../src/amber/example.cr#L2 (line two)))).should eq [unreadable_link]
    end

    it "reports a double-quoted title that holds an escaped quote" do
      problems_in(%q([src/amber/example.cr:2](../src/amber/example.cr#L2 "line \"two\""))).should eq [unreadable_link]
    end

    it "reports a link whose closing parenthesis is not on the label's line" do
      problems_in(%([src/amber/example.cr:2](../src/amber/example.cr#L2\n"line two"))).should eq [unreadable_link]
    end

    it "reports a comma-list label" do
      problems_in(%([src/amber/example.cr:1,3](../src/amber/example.cr#L1))).should eq [
        "src/amber/example.cr:1,3: the link's label is not one line or one range, so the link cannot be read",
      ]
    end

    it "reports a label with words after the line" do
      problems_in(%([src/amber/example.cr:2 and 3](../src/amber/example.cr#L2))).should eq [
        "src/amber/example.cr:2 and 3: the link's label is not one line or one range, so the link cannot be read",
      ]
    end

    it "reports a range anchor written without its second L" do
      problems_in(%([src/amber/example.cr:2-3](../src/amber/example.cr#L2-3))).should eq [
        "src/amber/example.cr:2-3: the link's anchor #L2-3 names no line, so the link cannot be read",
      ]
    end

    it "checks two cite links on one line" do
      problems_in(%([src/amber/example.cr:1](../src/amber/example.cr#L1) and [src/amber/example.cr:2](../src/amber/example.cr#L3))).should eq [
        "src/amber/example.cr:2: the link's anchor #L3 names other lines",
      ]
    end
  end
end
