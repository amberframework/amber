# frozen_string_literal: true

require "minitest/autorun"
require "fileutils"
require "tmpdir"
require_relative "rfc_map"

class RfcMapTest < Minitest::Test
  SPEC = "spec/example_spec.cr"
  ISSUE = "[#1870](https://github.com/amberframework/amber/issues/1870)"
  DECISION = "[record](decisions/0001-example.md)"

  def setup
    @open = true
    @map = RfcMap.new { |number| @open && number == "1870" }
  end

  # Keep the outside file and the fixture repository in one disposable directory.
  def in_repo
    Dir.mktmpdir do |root|
      Dir.mkdir("#{root}/repo")
      Dir.chdir("#{root}/repo") do
        Dir.mkdir("spec")
        Dir.mkdir("docs")
        Dir.mkdir("docs/decisions")
        File.write("docs/decisions/0001-example.md", "Decision")
        File.write(SPEC, "describe \"limit\" do\n  value.should eq 4\n  it \"accepts 4\" do\n")
        yield
      end
    end
  end

  def link(number = 3, path = SPEC)
    "[#{path}:#{number}](../#{path}#L#{number})"
  end

  def row(status = "yes", gap = "-", links = link)
    "| Field | §1 | source | #{links} | 4 | #{status} | #{gap} |"
  end

  def document(*rows)
    [RfcMap::START, RfcMap::FINISH, "## RFC 1234: Example", RfcMap::HEADER, RfcMap::DIVIDER,
     *rows, "", "| Other | supplemental table |", *boundaries].join("\n")
  end

  # The rows start on the fourth line of the section.
  def boundaries(*rows, required: [boundary("HEAD responses"), boundary("HTTP/1.1 bodyless framing")])
    ["### Boundary examples", RfcMap::BOUNDARY_START, RfcMap::BOUNDARY_HEADER, RfcMap::BOUNDARY_DIVIDER,
     *rows, *required, RfcMap::BOUNDARY_FINISH]
  end

  def boundary(input, smallest = "0 #{titled}", largest = "4 #{titled}")
    "| #{input} | 0 to 4 | §1 | #{smallest} | #{largest} | none |"
  end

  def titled(number = 3)
    link(number).sub(")", " \"accepts 4\")")
  end

  # A feature row on line 6 and boundary rows from line 13. The generated counts
  # move them to line 14 and line 21.
  def small_map(links: link, smallest: titled)
    inputs = ["Edge", "HEAD responses", "HTTP/1.1 bodyless framing"]
    section = boundaries(*inputs.map { |input| boundary(input, smallest) }, required: [])
    [RfcMap::START, RfcMap::FINISH, "## RFC 1234: Example", RfcMap::HEADER, RfcMap::DIVIDER,
     row("yes", "-", links), "", "Before | the section", "",
     *section.drop(1), "", "After the section", ""].join("\n")
  end

  # Generates a map for SPEC, then replaces the spec.
  def generate_then_change(spec, map = small_map)
    File.write(RfcMap::MAP, map)
    @map.run
    File.write(SPEC, spec)
  end

  def outputs
    [File.read(RfcMap::MAP), File.read(RfcMap::JSON_MAP)]
  end

  def refuses_run(message, **options)
    error = assert_raises(ArgumentError) { @map.run(**options) }
    assert_equal message, error.message
  end

  def features(json)
    JSON.parse(json).fetch("features")
  end

  def refuses(text, message)
    error = assert_raises(ArgumentError) { @map.render(text) }
    assert_equal message, error.message
  end

  def refuses_row(bad_row, message)
    refuses(document(bad_row), "docs/rfc-map.md:6: #{message}")
  end

  def test_first_and_last_lines_and_json_projection
    in_repo do
      text = document(row("yes", "-", "#{link(1)}<br>#{link(3)}"))
      markdown, json = @map.render(text)
      assert_equal [markdown, json], @map.render(markdown)
      assert_includes markdown, "| Total | 1 | 1 | 0 | 0 | 0 |"
      assert_equal [{ "rfc" => "RFC 1234", "section" => "§1", "feature" => "Field",
                      "status" => "yes", "spec" => "#{SPEC}:1", "issue" => nil,
                      "evidence" => { "#{SPEC}:1" => "limit", "#{SPEC}:3" => "limit > accepts 4" },
                      "source" => "source", "limits" => "4", "group" => "RFC 1234: Example" }], features(json)
      evidence = { "#{SPEC}:3" => "limit > accepts 4" }
      assert_equal [{ "input" => "HEAD responses", "evidence" => evidence },
                    { "input" => "HTTP/1.1 bodyless framing", "evidence" => evidence }], JSON.parse(json).fetch("boundaries")
    end
  end

  def test_real_paths_and_parent_components
    in_repo do
      assert_includes @map.render(document(row)).last, "#{SPEC}:3"
      File.write("outside_spec.cr", File.read(SPEC))
      %w[spec/../spec/example_spec.cr spec/../outside_spec.cr].each do |path|
        refuses_row(row("yes", "-", link(1, path)), "outside spec directory: #{path}")
      end
      missing = "spec/missing_spec.cr"
      refuses_row(row("yes", "-", link(1, missing)), "missing spec file: #{missing}")
    end
  end

  def test_symlinks_are_checked_after_resolution
    in_repo do
      path = "spec/link_spec.cr"
      File.symlink("example_spec.cr", path)
      text = document(row("yes", "-", link(1, path)))
      assert_includes @map.render(text).last, "#{path}:1"
      Dir.mkdir("spec-other")
      %w[spec-other/sibling_spec.cr ../outside_spec.cr].each do |target|
        File.write(target, File.read(SPEC))
        File.unlink(path)
        File.symlink(File.expand_path(target), path)
        refuses(text, "docs/rfc-map.md:6: outside spec directory: #{path}")
      end
    end
  end

  def test_spec_directory_itself_must_stay_in_the_checkout
    in_repo do
      File.rename("spec", "../external")
      File.symlink("../external", "spec")
      refuses_row(row, "outside spec directory: #{SPEC}")
    end
  end

  def test_citation_bounds_and_every_link
    in_repo do
      [link(0), link.sub("#L3", "#L1"), "missing"].each do |invalid|
        refuses_row(row("yes", "-", invalid), "expected a spec link: #{invalid}")
      end
      [2, 4].each do |number|
        refuses_row(row("yes", "-", "#{link}<br>#{link(number)}"), "#{SPEC}:#{number} must cite an it or describe")
      end
    end
  end

  def test_all_statuses_and_counts_by_standard
    in_repo do
      text = document(row, row("partial", DECISION), "", "## RFC 5678", RfcMap::HEADER,
                      RfcMap::DIVIDER, row("no", ISSUE), row("n/a"))
      markdown, json = @map.render(text)
      assert_includes markdown, "| RFC 1234: Example | 2 | 1 | 1 | 0 | 0 |"
      assert_includes markdown, "| RFC 5678 | 2 | 0 | 0 | 1 | 1 |"
      assert_includes markdown, "| Total | 4 | 1 | 1 | 1 | 1 |"
      assert_includes markdown, "1 of 3 applicable rows labeled `yes` (33.3%)"
      assert_equal [nil, "docs/decisions/0001-example.md", 1870, nil], features(json).map { |r| r["issue"] }
      ["pinned", ""].each { |status| refuses_row(row(status), "missing feature data or invalid boundary status") }
      refuses(document(row("n/a")), "no testable feature rows")
      refuses(document, "docs/rfc-map.md:6: empty feature table")
    end
  end

  def test_closed_issue_refuses_both_gap_states_and_a_decision_cannot_hide_it
    in_repo do
      %w[partial no].each do |status|
        @open = true
        assert_equal 1870, features(@map.render(document(row(status, ISSUE))).last).first["issue"]
        refuses_row(row(status, ISSUE.gsub("1870", "1871")), "expected open issue #1871")
        @open = false
        refuses_row(row(status, ISSUE), "expected open issue #1870")
        refuses_row(row(status, DECISION).sub("Field", ISSUE), "expected open issue #1870")
      end
    end
  end

  def test_failed_issue_lookup_stops_generation_even_with_output
    in_repo do
      @map = RfcMap.new
      failed = Struct.new(:success?).new(false)
      Open3.stub(:capture2, ["true\n", failed]) do
        refuses_row(row("partial", ISSUE), "could not check issue #1870")
      end
    end
  end

  def test_missing_or_malformed_gap
    in_repo do
      %w[partial no].each do |status|
        ["-", DECISION.sub("example", "missing"), "#{ISSUE} extra", ISSUE.sub("#1870", "#1871")].each do |gap|
          refuses_row(row(status, gap), "missing decision or open issue for #{status}: #{gap}")
        end
      end
    end
  end

  def test_counts_markers_must_be_unique_and_ordered
    text = document(row)
    [RfcMap::START, RfcMap::FINISH].each do |marker|
      refuses(text.sub(marker, ""), "expected one counts section")
      refuses(text.sub(marker, marker * 2), "expected one counts section")
    end
    refuses([RfcMap::FINISH, RfcMap::START].join("\n"), "expected one counts section")
  end

  def test_feature_table_and_required_fields
    in_repo do
      refuses(document(row).sub(RfcMap::HEADER, ""), "docs/rfc-map.md:6: feature outside its table")
      refuses_row(row.sub(" | 4", ""), "malformed feature row")
      %w[Field §1 source 4].each do |field|
        refuses_row(row.sub(" #{field} ", "  "), "missing feature data or invalid boundary status")
      end
    end
  end

  def refuses_without_writing(text, line, message)
    File.write(RfcMap::MAP, text)
    unchanged = '{"features":[],"boundaries":[]}'
    File.write(RfcMap::JSON_MAP, unchanged)
    [false, true].each do |check|
      error = assert_raises(ArgumentError) { @map.run(check: check) }
      assert_equal "docs/rfc-map.md:#{line}: #{message}", error.message
      assert_equal text, File.read(RfcMap::MAP)
      assert_equal unchanged, File.read(RfcMap::JSON_MAP)
    end
  end

  def test_misplaced_feature_cannot_disappear_beside_a_valid_one
    in_repo do
      @open = false
      extra = row("partial", ISSUE)
      refuses_without_writing(document(row, " #{extra}"), 7, "malformed feature row")
      refuses_without_writing(document(row, "", extra.delete_prefix("| ")), 8, "feature outside its table")
      table = ["## RFC 1", RfcMap::HEADER, RfcMap::DIVIDER, extra].join("\n")
      refuses_without_writing("#{table}\n#{document(row)}", 2, "feature before end of counts")
      refuses_without_writing(document(row).sub(RfcMap::FINISH, "#{extra}\n#{RfcMap::FINISH}"),
                              2, "feature before end of counts")
      refuses_without_writing(document(row, extra), 7, "expected open issue #1870")
    end
  end

  def test_each_table_requires_its_own_heading_and_divider
    in_repo do
      ["", "##   ", "##"].each do |heading|
        refuses(document(row).sub("## RFC 1234: Example", heading), "docs/rfc-map.md:4: missing standard heading")
      end
      refuses(document(row, "", RfcMap::HEADER, RfcMap::DIVIDER, row), "docs/rfc-map.md:8: missing standard heading")
      refuses(document(row).sub(RfcMap::DIVIDER, ""), "docs/rfc-map.md:5: expected feature divider")
      refuses(document(row, RfcMap::HEADER), "docs/rfc-map.md:7: missing feature data or invalid boundary status")
      refuses(document(row).split("\n").first(5).join("\n"), "docs/rfc-map.md:5: incomplete feature table")
      refuses_row(row.sub("Field", "Field|other"), "malformed feature row")
      refuses(document(row, RfcMap::DIVIDER), "docs/rfc-map.md:7: malformed feature row")
      refuses(document(row, "", "## RFC 2", RfcMap::HEADER, RfcMap::DIVIDER),
              "docs/rfc-map.md:11: empty feature table")
    end
  end

  def test_whitespace_cannot_stand_for_a_feature_field
    in_repo do
      7.times do |index|
        cells = row.delete_prefix("| ").delete_suffix(" |").split(" | ")
        cells[index] = " \t"
        refuses_row("| #{cells.join(" | ")} |", "missing feature data or invalid boundary status")
      end
    end
  end

  def test_each_secondary_issue_must_use_the_same_canonical_link
    in_repo do
      %w[partial no].each do |status|
        other = ISSUE.gsub("1870", "2287")
        @map = RfcMap.new { |number| %w[1870 2287].include?(number) }
        text = document(row(status, ISSUE).sub("Field", "HTTP::Headers#add and #{other}"))
        assert_equal 1870, features(@map.render(text).last).first["issue"]
        @map = RfcMap.new { |number| number == "1870" }
        refuses_without_writing(text, 6, "expected open issue #2287")
        ["[also](../../issues/2287)", "[x](/amberframework/amber/issues/2287)", "#2287",
         "[x](https://GitHub.com/AmberFramework/Amber/issues/2287)", "[x][closed]"].each do |link|
          refuses_without_writing(document(row(status, DECISION).sub("Field", link)), 6,
                                  "use canonical Amber issue links in gap rows")
        end
      end
    end
  end

  def command(*args)
    output, status = Open3.capture2e(RbConfig.ruby, File.expand_path("rfc_map.rb", __dir__), *args)
    [status.success?, output]
  end

  def test_command_line_generates_checks_moves_and_accepts
    in_repo do
      File.write(RfcMap::MAP, small_map)
      assert_equal [false, "docs/rfc-map.md is stale. Run ruby scripts/rfc_map.rb\n"], command("--check")
      [[], ["--check"], ["--move-links"], ["--accept", "#{SPEC}:3"]].each { |args| assert_equal [true, ""], command(*args) }

      File.write(SPEC, "\n" + File.read(SPEC))
      assert_equal [true, ""], command("--move-links")
      assert_includes File.read(RfcMap::MAP), link(4)

      File.write(SPEC, File.read(SPEC).sub("accepts 4", "takes 4"))
      refused = "docs/rfc-map.md:14: \"Field\" cites #{SPEC}:4, recorded as \"limit > accepts 4\". " \
                "That line now has \"limit > takes 4\". The recorded example is absent from that file\n"
      assert_equal [false, refused], command("--check")
      assert_equal [true, ""], command("--accept", "spec/other_spec.cr:1", "#{SPEC}:4")
      assert_equal [true, ""], command("--check")

      [["--other"], ["--check", "--move-links"], ["--move-links", "#{SPEC}:4"], ["--accept"],
       ["--accept", SPEC], ["--accept", "#{SPEC}:4", "--check"]].each do |args|
        assert_equal [false, "Usage: ruby scripts/rfc_map.rb [--check | --move-links | --accept SPEC:LINE...]\n"], command(*args)
      end
    end
  end

  def test_check_leaves_stale_outputs_untouched_and_generation_repairs_them
    in_repo do
      File.write(RfcMap::MAP, document(row))
      @map.run
      [RfcMap::MAP, RfcMap::JSON_MAP].each do |path|
        original = File.read(path)
        File.write(path, original.sub('"limits": "4"', '"limits": "5"')) if path == RfcMap::JSON_MAP
        File.write(path, original.sub("100.0%", "99.9%")) if path == RfcMap::MAP
        before = File.read(path)
        error = assert_raises(ArgumentError) { @map.run(check: true) }
        assert_equal "#{path} is stale. Run ruby scripts/rfc_map.rb", error.message
        assert_equal before, File.read(path)
        @map.run
        assert_equal original, File.read(path)
        @map.run(check: true)
      end
    end
  end

  def test_generation_twice_gives_the_same_bytes_and_keeps_the_text_around_the_section
    in_repo do
      File.write(RfcMap::MAP, small_map)
      @map.run
      first = outputs
      @map.run
      assert_equal first, outputs
      assert_equal small_map.split(RfcMap::FINISH).last, first.first.split(RfcMap::FINISH).last
    end
  end

  def test_an_example_is_named_by_its_title_as_written_and_the_open_blocks_around_it
    in_repo do
      File.write(SPEC, <<~'CRYSTAL')
        describe Limit do
          describe "closed" do
          end
          {1, 2}.each do |size|
            it "reads a spec" do
              <<-SPEC
                describe "text" do
                SPEC
            end
            it "accepts #{size} #{on ? "with \"{\" do" : {"a" => "}"}["a"]} (\"x\")", tags: "slow" do
              it_is do
              end
            end
            {3}.each do
              context "nested" do
                it "last" { }
              end
            end
          end
        end
        describe "next" do
      CRYSTAL
      title = '#{size} #{on ? "with \"{\" do" : {"a" => "}"}["a"]} (\"x\")'
      expected = { 1 => "Limit", 2 => "Limit > closed", 10 => "Limit > accepts #{title}",
                   16 => "Limit > nested > last", 21 => "next" }
      map = document(row("yes", "-", expected.keys.map { |line| link(line) }.join("<br>"))).gsub(titled, titled(10))
      assert_equal expected.transform_keys { |line| "#{SPEC}:#{line}" }, features(@map.render(map).last).first["evidence"]
      refuses(map.sub(link(16), link(15)), "docs/rfc-map.md:6: #{SPEC}:15 must cite an it or describe")
    end
  end

  def test_an_assignment_is_no_block
    in_repo do
      File.write(SPEC, <<~'CRYSTAL')
        describe "limit" do
          context = create_context(HTTP::Headers{"Accept" => accept})
          it = sizes.map do |size|
          end
          describe = sizes.map { |size| size }
          context : Hash(String, Int32) = {} of String => Int32
          it and that
          it "accepts 4" do
          end
          it description do
          end
          context Limit::Size do # closed
            it %(accepts "5") { }
          end
        end
      CRYSTAL
      expected = { 8 => "limit > accepts 4", 10 => "limit > description", 13 => 'limit > Limit::Size > %(accepts "5") { }' }
      map = document(row("yes", "-", expected.keys.map { |line| link(line) }.join("<br>"))).gsub(titled, titled(8))
      assert_equal expected.transform_keys { |line| "#{SPEC}:#{line}" }, features(@map.render(map).last).first["evidence"]
      [2, 3, 5, 6, 7].each do |line|
        refuses(map.sub(link(8), link(line)), "docs/rfc-map.md:6: #{SPEC}:#{line} must cite an it or describe")
      end
    end
  end

  # What a run says about the example recorded on line 3.
  def mismatch(now, today, name: "Field", line: 14)
    "docs/rfc-map.md:#{line}: \"#{name}\" cites #{SPEC}:3, recorded as \"limit > accepts 4\". " \
      "That line now has #{now}. The recorded example is #{today}"
  end

  STALE = "describe \"limit\" do\n  it \"refuses 5\" do\n  it \"accepts 3\" do\n  end\n  it \"accepts 4\" do\n"

  def test_a_stale_link_is_refused_until_move_links_follows_its_example
    in_repo do
      generate_then_change(STALE)
      before = outputs
      [false, true].each do |check|
        refuses_run(mismatch('"limit > accepts 3"', "now on line 5: run ruby scripts/rfc_map.rb --move-links"), check: check)
        assert_equal before, outputs
      end
      @map.run(move_links: true)
      assert_equal before.map { |text| text.gsub("#{SPEC}:3", "#{SPEC}:5").gsub("#L3", "#L5") }, outputs
      @map.run(check: true)
      after = outputs
      @map.run(move_links: true)
      assert_equal after, outputs
    end
  end

  def test_a_stale_boundary_link_is_refused
    in_repo do
      generate_then_change(STALE, small_map(links: link(1)))
      refuses_run(mismatch('"limit > accepts 3"', "now on line 5: run ruby scripts/rfc_map.rb --move-links",
                           name: "Edge", line: 21), check: true)
    end
  end

  def test_a_link_past_the_end_or_beside_an_example_names_the_recorded_one
    in_repo do
      ["describe \"limit\" do\n  it \"accepts 4\" do\n", "describe \"limit\" do\n  it \"accepts 4\" do\n  end\n"].each do |spec|
        File.write(SPEC, "describe \"limit\" do\n  value.should eq 4\n  it \"accepts 4\" do\n")
        FileUtils.rm_f(RfcMap::JSON_MAP)
        generate_then_change(spec)
        refuses_run(mismatch("no it or describe", "now on line 2: run ruby scripts/rfc_map.rb --move-links"), check: true)
      end
    end
  end

  def test_absent_and_ambiguous_examples_are_left_for_a_person
    in_repo do
      title = "  it \"accepts 4\" do\n"
      {
        "describe \"limit\" do\n\n  it \"accepts 5\" do\n" => ['"limit > accepts 5"', "absent from that file"],
        "describe \"other\" do\n\n#{title}" => ['"other > accepts 4"', "absent from that file"],
        "describe \"limit\" do\n#{title}  end\n#{title}" => ["no it or describe", "ambiguous, on lines 2, 4"],
      }.each do |spec, (now, today)|
        File.write(SPEC, "describe \"limit\" do\n  value.should eq 4\n#{title}")
        FileUtils.rm_f(RfcMap::JSON_MAP)
        generate_then_change(spec)
        before = outputs
        [{}, { check: true }].each { |options| refuses_run(mismatch(now, today), **options) }
        rows = { "Field" => 14, "Edge" => 21, "HEAD responses" => 22, "HTTP/1.1 bodyless framing" => 23 }
        refuses_run(rows.map { |name, line| mismatch(now, today, name: name, line: line) }.join("\n"), move_links: true)
        assert_equal before, outputs
      end
    end
  end

  def test_move_links_follows_the_others_past_an_absent_example
    in_repo do
      File.write(SPEC, "describe \"limit\" do\n  it \"accepts 3\" do\n  it \"accepts 4\" do\n  it \"accepts 5\" do\n")
      map = small_map(links: "#{link(2)}<br>#{link(3)}<br>#{link(4)}", smallest: titled(4))
      generate_then_change("describe \"limit\" do\n\n\n  it \"accepts 3\" do\n  it \"accepts 5\" do\n", map.gsub(titled(3), titled(4)))
      refuses_run(mismatch("no it or describe", "absent from that file"), move_links: true)
      evidence = { "#{SPEC}:4" => "limit > accepts 3", "#{SPEC}:3" => "limit > accepts 4", "#{SPEC}:5" => "limit > accepts 5" }
      assert_equal evidence.to_a, features(File.read(RfcMap::JSON_MAP)).first["evidence"].to_a
      assert_includes File.read(RfcMap::MAP), "#{link(4)}<br>#{link(3)}<br>#{link(5)}"

      # The person removes the absent example.
      File.write(RfcMap::MAP, File.read(RfcMap::MAP).sub("<br>#{link(3)}", ""))
      @map.run
      @map.run(check: true)
    end
  end

  def test_move_links_keeps_a_row_whose_links_would_meet_on_one_line
    in_repo do
      File.write(SPEC, "describe \"limit\" do\n  it \"accepts 3\" do\n  it \"accepts 4\" do\n")
      generate_then_change("describe \"limit\" do\n\n  it \"accepts 3\" do\n",
                           small_map(links: "#{link(2)}<br>#{link(3)}", smallest: titled(2)).gsub(titled(3), titled(2)))
      refuses_run(mismatch('"limit > accepts 3"', "absent from that file") + "\n" \
                  "docs/rfc-map.md:14: \"Field\" keeps its links: moving them would cite one line for two examples", move_links: true)
      assert_includes File.read(RfcMap::MAP), "#{link(2)}<br>#{link(3)}"
      evidence = { "#{SPEC}:2" => "limit > accepts 3", "#{SPEC}:3" => "limit > accepts 4" }
      assert_equal evidence, features(File.read(RfcMap::JSON_MAP)).first["evidence"]
    end
  end

  def test_an_author_points_one_row_at_another_example
    in_repo do
      File.write(SPEC, "describe \"limit\" do\n  it \"accepts 3\" do\n  it \"accepts 4\" do\n")
      File.write(RfcMap::MAP, small_map(links: link(2)))
      @map.run
      # Other rows already cite line 3. The new citation needs no option.
      File.write(RfcMap::MAP, File.read(RfcMap::MAP).sub(link(2), link(3)))
      refuses_run("docs/rfc-map.json is stale. Run ruby scripts/rfc_map.rb", check: true)
      @map.run
      assert_equal({ "#{SPEC}:3" => "limit > accepts 4" }, features(File.read(RfcMap::JSON_MAP)).first["evidence"])

      # A new row does not inherit what another row recorded for its line.
      File.write(SPEC, "describe \"limit\" do\n\n  it \"accepts 3\" do\n  it \"accepts 4\" do\n")
      new_row = row.sub("Field", "New")
      File.write(RfcMap::MAP, File.read(RfcMap::MAP).gsub(titled, titled(4)).sub(row, "#{row("yes", "-", link(4))}\n#{new_row}"))
      @map.run
      assert_equal({ "#{SPEC}:3" => "limit > accepts 3" }, features(File.read(RfcMap::JSON_MAP)).last["evidence"])
    end
  end

  def test_accept_records_only_the_named_line
    in_repo do
      File.write(SPEC, "describe \"limit\" do\n  it \"accepts 3\" do\n  it \"accepts 4\" do\n")
      generate_then_change("describe \"limit\" do\n  it \"takes 3\" do\n  it \"takes 4\" do\n",
                           small_map(links: "#{link(2)}<br>#{link(3)}"))
      refuses_run(mismatch('"limit > takes 4"', "absent from that file"), accept: ["#{SPEC}:2"])
      @map.run(accept: ["#{SPEC}:2", "#{SPEC}:3"])
      @map.run(check: true)
      assert_equal ["limit > takes 3", "limit > takes 4"], features(File.read(RfcMap::JSON_MAP)).first["evidence"].values
      File.write(SPEC, "describe \"limit\" do\n")
      refuses_run("docs/rfc-map.md:14: #{SPEC}:2 must cite an it or describe", accept: ["#{SPEC}:2", "#{SPEC}:3"])
    end
  end

  def test_a_renamed_row_and_rows_with_one_name_keep_their_records
    in_repo do
      generate_then_change(STALE)
      stale = "now on line 5: run ruby scripts/rfc_map.rb --move-links"
      File.write(RfcMap::MAP, File.read(RfcMap::MAP).sub("| Field |", "| Renamed |"))
      refuses_run(mismatch('"limit > accepts 3"', stale, name: "Renamed"), check: true)

      File.write(SPEC, "describe \"limit\" do\n  it \"accepts 3\" do\n  it \"accepts 4\" do\n")
      FileUtils.rm_f(RfcMap::JSON_MAP)
      map = small_map.sub(row, [row, row("yes", "-", link(2))].join("\n"))
      generate_then_change(STALE, map)
      refuses_run(mismatch('"limit > accepts 3"', stale), check: true)
    end
  end

  def test_a_repeated_reference_is_refused
    in_repo do
      refuses_row(row("yes", "-", "#{link}<br>#{link(1)}<br>#{link}<br>#{link}"), "#{SPEC}:3 appears 3 times")
      refuses(small_map(smallest: "#{titled} and #{titled}"), "docs/rfc-map.md:13: #{SPEC}:3 appears 2 times")
      # One example can prove the smallest and the largest value.
      assert_equal 2, boundary("Edge").scan(titled).size
      @map.render(document(row))
    end
  end

  def test_head_and_304_coverage_are_required
    in_repo do
      { "HEAD responses" => "HEAD", "HTTP/1.1 bodyless framing" => "304" }.each do |input, subject|
        File.write(RfcMap::MAP, small_map)
        FileUtils.rm_f(RfcMap::JSON_MAP)
        @map.run
        File.write(RfcMap::MAP, small_map.sub("| #{input} |", "| Other |"))
        [false, true].each do |check|
          refuses_run("docs/rfc-map.md: the RFC 9112 boundaries need the row \"#{input}\" for #{subject} coverage", check: check)
        end
      end
    end
  end

  def test_the_boundaries_section_and_its_rows_are_complete
    in_repo do
      [RfcMap::BOUNDARY_START, RfcMap::BOUNDARY_FINISH].each do |marker|
        ["", marker * 2].each { |other| refuses(small_map.sub(marker, other), "expected one RFC 9112 boundaries section") }
      end
      swapped = small_map.sub(RfcMap::BOUNDARY_START, "x").sub(RfcMap::BOUNDARY_FINISH, RfcMap::BOUNDARY_START)
                         .sub("x\n", "#{RfcMap::BOUNDARY_FINISH}\n")
      refuses(swapped, "expected one RFC 9112 boundaries section")
      [[RfcMap::BOUNDARY_START, "a #{RfcMap::BOUNDARY_START}"], [RfcMap::BOUNDARY_FINISH, "a #{RfcMap::BOUNDARY_FINISH}"],
       [RfcMap::BOUNDARY_HEADER, "| Input |"],
       ["#{RfcMap::BOUNDARY_HEADER}\n#{RfcMap::BOUNDARY_DIVIDER}", RfcMap::BOUNDARY_HEADER]].each do |original, other|
        refuses(small_map.sub(original, other), "expected the RFC 9112 boundaries table between its markers")
      end

      edge = boundary("Edge", titled)
      refuse_edge = lambda do |line, message|
        refuses(small_map.sub(edge, line), "docs/rfc-map.md:13: #{message}")
      end
      ["", edge.delete_prefix("| "), edge.delete_suffix(" |"), edge.sub(" none |", ""),
       edge.sub(" none ", "   ")].each { |line| refuse_edge.call(line, "malformed boundary row") }
      refuse_edge.call(edge.gsub(titled, "4"), "boundary row cites no example")
      ["[Four](../#{SPEC}#L3)", "#{SPEC}:3"].each do |stray|
        refuse_edge.call(edge.sub("none", stray), "expected a spec link: #{stray.sub("[Four", "")}")
      end
      refuse_edge.call(edge.sub("none", link.sub("#L3", "#L1")), "expected a spec link: #{SPEC}:3")
      refuse_edge.call(edge.sub("none", link(3, "spec/missing_spec.cr")), "missing spec file: spec/missing_spec.cr")
    end
  end

  def test_an_unreadable_json_map_stops_every_run
    in_repo do
      File.write(RfcMap::MAP, document(row))
      good = '{"feature":"Field","input":"Edge","evidence":{}}'
      no_rows = ["null", "123", "true", '"text"', "{}", "[null]", "[[]]", "[{}]",
                 *['"feature":"Field","input":"Edge"', '"evidence":{}'].map { |part| "[{#{part}}]" },
                 *["null", "[]", '"text"', '{"spec/example_spec.cr:3":null}'].map { |other| "[#{good.sub("{}", other)}]" },
                 "[#{good.gsub(/"Field"|"Edge"/, "null")}]", "[#{good},null]"]
      sections = no_rows.flat_map do |rows|
        ["{\"features\":#{rows},\"boundaries\":[]}", "{\"features\":[],\"boundaries\":#{rows}}"]
      end
      ["", "<<<<<<< HEAD\n{}", "\"\xFF\"", "null", "123", "true", '"text"', "[]", "{}", '{"features":[]}',
       '{"boundaries":[]}', *sections].each do |json|
        File.write(RfcMap::JSON_MAP, json)
        [{}, { check: true }, { move_links: true }].each do |options|
          refuses_run("docs/rfc-map.json does not hold the recorded examples. " \
                      "Restore it from v2-dev, then run ruby scripts/rfc_map.rb", **options)
        end
        assert_equal json, File.read(RfcMap::JSON_MAP)
      end
    end
  end

  # The repository's own map, without a question to GitHub about its open issues.
  def test_the_live_map_names_the_example_on_every_cited_line
    Dir.chdir(File.expand_path("..", __dir__)) do
      markdown, json = RfcMap.new { true }.render(File.read(RfcMap::MAP))
      assert_equal File.read(RfcMap::MAP), markdown
      assert_equal File.read(RfcMap::JSON_MAP), json
    end
  end
end
