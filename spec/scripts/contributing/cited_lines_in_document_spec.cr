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

private def unreadable_link_problem(label : String) : String
  %(#{label}: the link's target or title cannot be read (write the title in double quotes, holding no " or \\))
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

    it "reports a leading parent component" do
      problems_in("../spec/example.cr:1").should eq ["../spec/example.cr:1: the path leaves the repository"]
    end

    it "checks a leading parent component in a link and a reference definition" do
      problems_in(<<-MARKDOWN).should eq [
        [`../spec/a.cr`:1](../spec/a.cr#L1)

        [`../spec/b.cr`:1]: ../spec/b.cr#L1
        MARKDOWN
        "../spec/b.cr:1: the path leaves the repository",
        "../spec/a.cr:1: the path leaves the repository",
      ]
    end

    it "reads a symlink within the checkout" do
      with_checkout do |root|
        File.symlink("example.cr", File.join(root, "src/amber/link.cr"))
        Contributing::CitedLinesInDocument.new("src/amber/link.cr:3", File.join(root, "src/..")).list_of_problems.should be_empty
      end
    end

    it "refuses a sibling with the same prefix for both line counts and link titles" do
      with_checkout do |parent|
        root = File.join(parent, "head")
        sibling = File.join(parent, "head-other")
        Dir.mkdir_p(File.join(root, "spec"))
        Dir.mkdir_p(sibling)
        File.write(File.join(sibling, "example.cr"), "external\n")
        File.symlink(sibling, File.join(root, "spec/link"))
        File.symlink(File.join(sibling, "example.cr"), File.join(root, "spec/file.cr"))
        document = %(spec/file.cr:1 and [spec/link/example.cr:1](spec/link/example.cr#L1 "other"))
        before = GC.stats.total_bytes
        Contributing::CitedLinesInDocument.new(document, root).list_of_problems.should eq [
          "spec/file.cr:1: the path leaves the repository",
          "spec/link/example.cr:1: the path leaves the repository",
        ]
        (GC.stats.total_bytes - before).should be < 1_048_576_u64
      end
    end
  end

  context "text that is not an Amber citation" do
    it "accepts a description without citations" do
      problems_in("Fix the contribution checks.").should be_empty
    end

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

  context "a reference-style cite link" do
    it "accepts a full reference whose definition names the label's lines and carries its title" do
      problems_in(<<-MARKDOWN).should be_empty
        See [src/amber/example.cr:2-3][two] here.

        [two]: ../src/amber/example.cr#L2-L3 "line two"
        MARKDOWN
    end

    it "accepts a collapsed reference and a definition whose own label is the cite" do
      problems_in(<<-MARKDOWN).should be_empty
        See [src/amber/example.cr:3][] here.

        [src/amber/example.cr:3]: ../src/amber/example.cr#L3 "line three"
        MARKDOWN
    end

    it "matches a reference whatever its letter case and spacing" do
      problems_in(<<-MARKDOWN).should be_empty
        See [src/amber/example.cr:1][Line  One].

        [line one]: ../src/amber/example.cr#L1
        MARKDOWN
    end

    it "names a definition whose anchor ends one line past the label's range" do
      problems_in(<<-MARKDOWN).should eq ["src/amber/example.cr:2-3: the link's anchor #L2-L4 names other lines"]
        See [src/amber/example.cr:2-3][two].

        [two]: ../src/amber/example.cr#L2-L4
        MARKDOWN
    end

    it "names a definition whose target is another file and whose title is not on the line" do
      problems_in(<<-MARKDOWN).should eq [
        See [src/amber/example.cr:1][one].

        [one]: ../src/amber/other.cr#L1 "line two"
        MARKDOWN
        "src/amber/example.cr:1: the link's target ../src/amber/other.cr#L1 names another file",
        %(src/amber/example.cr:1: the link's title "line two" is not on that line),
      ]
    end

    it "reports a definition whose title is in single quotes as unreadable" do
      problems_in(<<-MARKDOWN).should eq [unreadable_link_problem("src/amber/example.cr:2")]
        See [src/amber/example.cr:2][two].

        [two]: ../src/amber/example.cr#L2 'line two'
        MARKDOWN
    end

    it "names a definition whose own cite label its anchor does not match, with no link using it" do
      problems_in("[src/amber/example.cr:2]: ../src/amber/example.cr#L3").should eq [
        "src/amber/example.cr:2: the link's anchor #L3 names other lines",
      ]
    end

    it "reports a definition whose own cite label is past the file's end" do
      problems_in("[src/amber/example.cr:4]: ../src/amber/example.cr#L4").should eq [
        "src/amber/example.cr:4: the file has 3 lines",
      ]
    end

    it "reports a reference with no definition" do
      problems_in("See [src/amber/example.cr:2][missing].").should eq [
        "src/amber/example.cr:2: the link's reference [missing] has no definition",
      ]
    end

    it "reports a collapsed reference with no definition" do
      problems_in("See [src/amber/example.cr:2][].").should eq [
        "src/amber/example.cr:2: the link's reference [src/amber/example.cr:2] has no definition",
      ]
    end

    it "reads no definition inside a fenced code block, with backticks or tildes" do
      problems_in(<<-MARKDOWN).should eq [
        ```markdown
        [two]: ../src/amber/example.cr#L2
        ```
        ~~~
        [src/amber/example.cr:3]: ../src/amber/other.cr#L3
        ```
        ~~~
        See [src/amber/example.cr:2][two].
        MARKDOWN
        "src/amber/example.cr:2: the link's reference [two] has no definition",
      ]
    end

    it "skips a cite link and its definition inside one fence, and a fenced link with no definition" do
      problems_in(<<-MARKDOWN).should be_empty
        ```markdown
        See [src/amber/example.cr:2][two] and [src/amber/example.cr:3][missing].
        Inline [src/amber/example.cr:2](../src/amber/other.cr#L9).

        [two]: ../src/amber/example.cr#L2
        ```
        MARKDOWN
    end

    it "keeps a fence open on a fence line with an info string and closes it on a bare one" do
      problems_in(<<-MARKDOWN).should eq [
        ```crystal
        [two]: ../src/amber/example.cr#L2
        ```ruby
        [src/amber/example.cr:2](../src/amber/other.cr#L2)
        ```
        See [src/amber/example.cr:2][two].
        MARKDOWN
        "src/amber/example.cr:2: the link's reference [two] has no definition",
      ]
    end

    it "reads a line of three backticks with a backtick after them as text, and checks the links after it" do
      problems_in(<<-MARKDOWN).should eq ["src/amber/example.cr:2: the link's target ../src/amber/other.cr#L2 names another file"]
        ```x``` is inline code
        [src/amber/example.cr:2](../src/amber/other.cr#L2)
        MARKDOWN
    end

    it "opens a tilde fence whose info string holds a backtick" do
      problems_in("~~~ `x`\n[src/amber/example.cr:2](../src/amber/other.cr#L2)\n~~~\n").should be_empty
    end

    it "treats everything after a fence that never closes as code" do
      problems_in("```\n[src/amber/example.cr:2](../src/amber/other.cr#L2)\n").should be_empty
    end

    it "reads a definition after a fenced code block closes" do
      problems_in(<<-MARKDOWN).should be_empty
        ```
        code
        ```
        See [src/amber/example.cr:2][two].

        [two]: ../src/amber/example.cr#L2
        MARKDOWN
    end

    it "reports a reference not closed on the label's line" do
      problems_in("See [src/amber/example.cr:2][two\nmore].").should eq [
        "src/amber/example.cr:2: the link's reference cannot be read (close it on the label's line)",
      ]
    end
  end

  context "a label with the backtick before the colon" do
    it "accepts an anchor on the label's line" do
      problems_in(%([`src/amber/example.cr`:2](../src/amber/example.cr#L2 "line two"))).should be_empty
    end

    it "names an anchor one line past the label" do
      problems_in(%([`src/amber/example.cr`:2](../src/amber/example.cr#L3))).should eq [
        "src/amber/example.cr:2: the link's anchor #L3 names other lines",
      ]
    end

    it "names a label line one past the file's end" do
      problems_in(%([`src/amber/example.cr`:4](../src/amber/example.cr#L4))).should eq [
        "src/amber/example.cr:4: the file has 3 lines",
      ]
    end
  end

  context "a GitHub target" do
    it "accepts a blob URL into this repository in any letter case of scheme, host and names, and with no scheme" do
      problems_in(<<-MARKDOWN).should be_empty
        [src/amber/example.cr:2](HTTPS://GitHub.com/AmberFramework/Amber/blob/0123abc/src/amber/example.cr#L2)
        [src/amber/example.cr:3](//github.com/amberframework/amber/blob/v2-dev/src/amber/example.cr#L3)
        [src/amber/example.cr:1](http://github.com/amberframework/amber/blob/v2-dev/src/amber/example.cr#L1)
        MARKDOWN
    end

    it "names a blob URL whose ref has a slash, since its path cannot be told from the ref" do
      problems_in(%([src/amber/example.cr:2](https://github.com/amberframework/amber/blob/fix/2191-a/src/amber/example.cr#L2))).should eq [
        "src/amber/example.cr:2: the link's target https://github.com/amberframework/amber/blob/fix/2191-a/src/amber/example.cr#L2 names another file",
      ]
    end

    it "names a blob URL into another path of this repository with the same ending" do
      problems_in(%([src/amber/example.cr:2](https://github.com/amberframework/amber/blob/v2-dev/lib/x/src/amber/example.cr#L2))).should eq [
        "src/amber/example.cr:2: the link's target https://github.com/amberframework/amber/blob/v2-dev/lib/x/src/amber/example.cr#L2 names another file",
      ]
    end

    it "names a URL into this repository that is not a blob" do
      problems_in(%([src/amber/example.cr:2](https://github.com/amberframework/amber/tree/v2-dev/src/amber/example.cr#L2))).should eq [
        "src/amber/example.cr:2: the link's target https://github.com/amberframework/amber/tree/v2-dev/src/amber/example.cr#L2 names another file",
      ]
    end

    it "names a scheme-relative URL into a fork" do
      problems_in(%([src/amber/example.cr:2](//github.com/someone/amber/blob/v2-dev/src/amber/example.cr#L2))).should eq [
        "src/amber/example.cr:2: the link's target //github.com/someone/amber/blob/v2-dev/src/amber/example.cr#L2 names another repository",
      ]
    end

    it "names an upper-case scheme into a fork" do
      problems_in(%([src/amber/example.cr:2](HTTPS://github.com/someone/amber/blob/v2-dev/src/amber/example.cr#L2))).should eq [
        "src/amber/example.cr:2: the link's target HTTPS://github.com/someone/amber/blob/v2-dev/src/amber/example.cr#L2 names another repository",
      ]
    end

    it "names another scheme on this repository's path and a scheme with no //" do
      problems_in(<<-MARKDOWN).should eq [
        [src/amber/example.cr:2](ftp://github.com/amberframework/amber/blob/v2-dev/src/amber/example.cr#L2)
        [src/amber/example.cr:3](mailto:src/amber/example.cr#L3)
        MARKDOWN
        "src/amber/example.cr:2: the link's target ftp://github.com/amberframework/amber/blob/v2-dev/src/amber/example.cr#L2 names another repository",
        "src/amber/example.cr:3: the link's target mailto:src/amber/example.cr#L3 names another repository",
      ]
    end

    it "names a backslash-led fork URL as another repository" do
      problems_in(<<-MARKDOWN).should eq [
        [src/amber/example.cr:2](\\\\github.com/someone/amber/blob/v2-dev/src/amber/example.cr#L2)
        [src/amber/example.cr:3](/\\github.com/someone/amber/blob/v2-dev/src/amber/example.cr#L3)
        MARKDOWN
        "src/amber/example.cr:2: the link's target \\\\github.com/someone/amber/blob/v2-dev/src/amber/example.cr#L2 names another repository",
        "src/amber/example.cr:3: the link's target /\\github.com/someone/amber/blob/v2-dev/src/amber/example.cr#L3 names another repository",
      ]
    end

    it "accepts a backslash-led blob URL into this repository" do
      problems_in(%([src/amber/example.cr:2](\\\\github.com/amberframework/amber/blob/v2-dev/src/amber/example.cr#L2))).should be_empty
    end

    it "names a scheme-relative fork URL given through a reference definition" do
      problems_in(<<-MARKDOWN).should eq [
        See [src/amber/example.cr:2][fork].

        [fork]: //github.com/someone/amber/blob/v2-dev/src/amber/example.cr#L2
        MARKDOWN
        "src/amber/example.cr:2: the link's target //github.com/someone/amber/blob/v2-dev/src/amber/example.cr#L2 names another repository",
      ]
    end

    it "names a blob URL into a fork" do
      problems_in(%([src/amber/example.cr:2](https://github.com/someone/amber/blob/v2-dev/src/amber/example.cr#L2))).should eq [
        "src/amber/example.cr:2: the link's target https://github.com/someone/amber/blob/v2-dev/src/amber/example.cr#L2 names another repository",
      ]
    end

    it "names a blob URL into another repository of the organization" do
      problems_in(%([src/amber/example.cr:2](https://github.com/amberframework/mica/blob/main/src/amber/example.cr#L2))).should eq [
        "src/amber/example.cr:2: the link's target https://github.com/amberframework/mica/blob/main/src/amber/example.cr#L2 names another repository",
      ]
    end

    it "names a URL on another host" do
      problems_in(%([src/amber/example.cr:2](http://example.com/src/amber/example.cr#L2))).should eq [
        "src/amber/example.cr:2: the link's target http://example.com/src/amber/example.cr#L2 names another repository",
      ]
    end
  end
end
