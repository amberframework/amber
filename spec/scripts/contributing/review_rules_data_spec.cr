require "spec"
require "yaml"

# The rule data is read by pre-review, code-review and (later) amber-lsp, so
# its shape is checked here: every rule has the fields those readers use,
# every `line_regex` pattern finds its own bad example and passes its good
# one, and docs/contributing/defect-patterns.md and the rules name the same
# patterns. Patterns run through Perl, as the pre-review scan runs them;
# crystal-alpha's Regex engine (Mica) has no lookaround, which three of
# them use.

private RULE_DATA_PATH = File.expand_path("../../../docs/contributing/review_rules.yml", __DIR__)
private CATALOG_PATH   = File.expand_path("../../../docs/contributing/defect-patterns.md", __DIR__)
private CHECK_KINDS    = %w[judgment line_regex builtin ci]
private CATALOG_LINK   = "docs/contributing/defect-patterns.md#"

# A row of the page's table: `| [Name](#anchor) | `amber-review/id` | ...`.
private CATALOG_TABLE_ROW = /\A\|\s*\[[^\]]*\]\(#([a-z0-9-]+)\)\s*\|\s*`(amber-review\/[a-z0-9-]+)`/

# The number of lines of *text* that *pattern* matches, read by Perl.
private def matching_line_count(pattern : String, text : String) : UInt32
  output = IO::Memory.new
  status = Process.run("perl", ["-ne", "print if /$ENV{PAT}/"], env: {"PAT" => pattern}, input: IO::Memory.new(text), output: output, error: Process::Redirect::Inherit)
  raise "perl could not run #{pattern.inspect}" unless status.success?
  output.to_s.lines.size.to_u32
end

# The `## ` heading slugs of *catalog*, the way GitHub anchors them.
private def list_of_catalog_anchors(catalog : String) : Set(String)
  catalog.lines.compact_map do |line|
    next unless line.starts_with?("## ")
    line.lchop("## ").strip.downcase.gsub(/[^a-z0-9 -]/, "").tr(" ", "-")
  end.to_set
end

# Keep the signed YAML value until both bounds have been checked. The
# contributor process reads a published version as a UInt32.
private def rule_version_problem(rule : YAML::Any, top_version : UInt32) : String?
  field = rule["rules_version"]?
  return "no rules_version" unless field
  rule_version = field.as_i64?
  return "rules_version must be a whole number" unless rule_version
  return "rules_version #{rule_version} is below 1" if rule_version < 1
  return unless rule_version > top_version
  # Keep the existing diagnostic for versions the contributor process can represent.
  if rule_version > UInt32::MAX
    "rules_version #{rule_version} is above #{top_version}"
  else
    "rules_version #{rule_version} is above the file's #{top_version}"
  end
end

private def check_rule_enforcement(rule : YAML::Any, id : String, list_of_problems : Array(String)) : Nil
  enforced_from = rule["enforced_from"]?.try(&.as_s?)
  is_waiting = !rule["becomes_enforced_when"]?.nil?
  case enforced_from
  when "enforced" then list_of_problems << "#{id}: enforced but still has becomes_enforced_when" if is_waiting
  when "advisory" then list_of_problems << "#{id}: advisory without becomes_enforced_when" unless is_waiting
  else                 list_of_problems << "#{id}: enforced_from is #{enforced_from.inspect}"
  end
  review_severity = rule["review_severity"]?.try(&.as_s?)
  list_of_problems << "#{id}: review_severity is #{review_severity.inspect}" unless {"MAJOR", "MINOR"}.includes?(review_severity)
end

private def check_rule_kind(rule : YAML::Any, id : String, list_of_problems : Array(String)) : Nil
  kind = rule["check"]?.try(&.["kind"]?).try(&.as_s?)
  list_of_problems << "#{id}: check kind is #{kind.inspect}" unless CHECK_KINDS.includes?(kind)
  if kind == "line_regex"
    pattern = rule["check"]["pattern"]?.try(&.as_s?)
    bad_example = rule["examples"]?.try(&.["bad"]?).try(&.as_s?)
    good_example = rule["examples"]?.try(&.["good"]?).try(&.as_s?)
    if pattern.nil? || bad_example.nil? || good_example.nil?
      list_of_problems << "#{id}: a line_regex rule needs check.pattern, examples.good and examples.bad"
    else
      list_of_problems << "#{id}: the pattern does not match its bad example" if matching_line_count(pattern, bad_example) == 0
      good_matches = matching_line_count(pattern, good_example)
      list_of_problems << "#{id}: the pattern matches #{good_matches} line(s) of its good example" if good_matches > 0
    end
  end
  if kind == "ci"
    # pre-review step 3 runs check.command when the rule's CI job is
    # missing; for program fail_on_parent it runs prepare-pull-request step 6.
    program = rule["check"]["program"]?.try(&.as_s?)
    if program.nil?
      list_of_problems << "#{id}: a ci rule needs check.program"
    elsif program != "fail_on_parent" && rule["check"]["command"]?.nil?
      list_of_problems << "#{id}: a ci rule needs check.command"
    end
  end
end

private def check_catalog_links(catalog : String, anchors : Set(String), list_of_ids : Set(String),
                                anchor_by_cataloged_id : Hash(String, String), list_of_problems : Array(String)) : Nil
  catalog.scan(/amber-review\/[a-z0-9-]+/) do |match|
    list_of_problems << "defect-patterns.md names #{match[0]}, which is not a rule" unless list_of_ids.includes?(match[0])
  end
  anchor_by_cataloged_id.each_key do |id|
    list_of_problems << "defect-patterns.md does not name #{id}" unless catalog.includes?(id)
  end
  list_of_linked_anchors = anchor_by_cataloged_id.values.to_set
  anchors.each do |anchor|
    list_of_problems << "defect-patterns.md section ##{anchor} has no rule" unless list_of_linked_anchors.includes?(anchor)
  end
  catalog.each_line do |line|
    match = CATALOG_TABLE_ROW.match(line)
    next unless match
    anchor = match[1]
    id = match[2]
    next if anchor_by_cataloged_id[id]? == anchor
    list_of_problems << "defect-patterns.md row ##{anchor} names #{id}, whose source does not link that section"
  end
end

# Each problem with the shape of *rule_data* and its agreement with *catalog*, one line each.
private def list_of_rule_data_problems(rule_data : String, catalog : String) : Array(String)
  document = YAML.parse(rule_data)
  file_version = document["rules_version"]?.try(&.as_i64?)
  return ["rules_version: missing or not a number"] unless file_version
  return ["rules_version: #{file_version} is not from 1 through #{UInt32::MAX}"] unless 1 <= file_version <= UInt32::MAX
  top_version = file_version.to_u32
  list_of_rules = document["rules"]?.try(&.as_a?)
  return ["rules: missing or not a list"] unless list_of_rules
  list_of_problems = [] of String
  list_of_ids = Set(String).new
  anchor_by_cataloged_id = {} of String => String
  anchors = list_of_catalog_anchors(catalog)
  list_of_rules.each do |rule|
    id = rule["id"]?.try(&.as_s?) || "(rule without an id)"
    list_of_problems << "#{id}: listed twice" unless list_of_ids.add?(id)
    list_of_problems << "#{id}: no title" unless rule["title"]?.try(&.as_s?)
    if problem = rule_version_problem(rule, top_version)
      list_of_problems << "#{id}: #{problem}"
    end
    check_rule_enforcement(rule, id, list_of_problems)
    check_rule_kind(rule, id, list_of_problems)
    source = rule["source"]?.try(&.as_s?) || ""
    if link_start = source.index(CATALOG_LINK)
      anchor = source[(link_start + CATALOG_LINK.size)..].split(/[^a-z0-9-]/, 2).first
      list_of_problems << "#{id}: defect-patterns.md has no section ##{anchor}" unless anchors.includes?(anchor)
      anchor_by_cataloged_id[id] = anchor
    end
  end
  check_catalog_links(catalog, anchors, list_of_ids, anchor_by_cataloged_id, list_of_problems)
  list_of_problems
end

private def rule_text(id : String = "amber-review/example", pattern : String = "\\bnot_nil!", good : String = "value", bad : String = "value.not_nil!", extra : String = "") : String
  String.build do |text|
    text << "  - id: " << id << "\n"
    text << "    title: Example\n    rules_version: 9\n    enforced_from: enforced\n    review_severity: MAJOR\n"
    text << "    source: \"docs/contributing/defect-patterns.md#example-pattern\"\n"
    text << "    check:\n      kind: line_regex\n      pattern: '" << pattern << "'\n"
    text << "    examples:\n      good: |\n        " << good << "\n      bad: |\n        " << bad << "\n"
    text << extra
  end
end

private CATALOG_FOR_EXAMPLES = "# Patterns\n\n## Example pattern\n\nRule: `amber-review/example`.\n"

private def rule_data(*list_of_rules : String) : String
  "rules_version: 9\nrules:\n" + list_of_rules.join
end

describe "docs/contributing/review_rules.yml" do
  it "has no shape problem and agrees with docs/contributing/defect-patterns.md" do
    list_of_rule_data_problems(File.read(RULE_DATA_PATH), File.read(CATALOG_PATH)).should be_empty
  end

  it "is at rules_version 9 or later" do
    YAML.parse(File.read(RULE_DATA_PATH))["rules_version"].as_i64.should be >= 9
  end

  context "at the boundary: a rule whose pattern matches its bad example and not its good one" do
    it "gives no problem" do
      list_of_rule_data_problems(rule_data(rule_text), CATALOG_FOR_EXAMPLES).should be_empty
    end

    it "gives no problem for a rule at the file's own rules_version" do
      list_of_rule_data_problems(rule_data(rule_text), CATALOG_FOR_EXAMPLES).none?(&.includes?("rules_version")).should be_true
    end
  end

  context "just past the boundary: a pattern that misses its bad example or matches its good one" do
    it "names a pattern that does not match its bad example" do
      list_of_rule_data_problems(rule_data(rule_text(bad: "value.to_s")), CATALOG_FOR_EXAMPLES).should eq(
        ["amber-review/example: the pattern does not match its bad example"])
    end

    it "names a pattern that matches one line of its good example" do
      list_of_rule_data_problems(rule_data(rule_text(good: "value.not_nil!")), CATALOG_FOR_EXAMPLES).should eq(
        ["amber-review/example: the pattern matches 1 line(s) of its good example"])
    end

    it "runs lookahead patterns, which crystal-alpha's Regex engine refuses" do
      list_of_rule_data_problems(rule_data(rule_text(pattern: "\\bread_(?!limit\\b)\\w+", good: "read_limit", bad: "read_all")), CATALOG_FOR_EXAMPLES).should be_empty
    end
  end

  context "just past the boundary: rule fields" do
    it "names a rule listed twice" do
      list_of_rule_data_problems(rule_data(rule_text, rule_text), CATALOG_FOR_EXAMPLES).should eq ["amber-review/example: listed twice"]
    end

    it "gives no problem for a rule at rules_version 1, the lowest a rule can carry" do
      text = rule_text.sub("rules_version: 9", "rules_version: 1")
      list_of_rule_data_problems(rule_data(text), CATALOG_FOR_EXAMPLES).should be_empty
    end

    it "names a rule whose rules_version is 0, one below the lowest" do
      text = rule_text.sub("rules_version: 9", "rules_version: 0")
      list_of_rule_data_problems(rule_data(text), CATALOG_FOR_EXAMPLES).should eq ["amber-review/example: rules_version 0 is below 1"]
    end

    it "names a rule whose rules_version is negative" do
      text = rule_text.sub("rules_version: 9", "rules_version: -1")
      list_of_rule_data_problems(rule_data(text), CATALOG_FOR_EXAMPLES).should eq ["amber-review/example: rules_version -1 is below 1"]
    end

    it "names a rule with no rules_version" do
      text = rule_text.sub("    rules_version: 9\n", "")
      list_of_rule_data_problems(rule_data(text), CATALOG_FOR_EXAMPLES).should eq ["amber-review/example: no rules_version"]
    end

    it "names a rule whose rules_version is one above the file's" do
      text = rule_text.sub("rules_version: 9", "rules_version: 10")
      list_of_rule_data_problems(rule_data(text), CATALOG_FOR_EXAMPLES).should eq ["amber-review/example: rules_version 10 is above the file's 9"]
    end

    it "accepts the largest UInt32 version when the file carries it too" do
      text = rule_text.sub("rules_version: 9", "rules_version: 4294967295")
      versioned_rules = rule_data(text).sub("rules_version: 9", "rules_version: 4294967295")
      list_of_rule_data_problems(versioned_rules, CATALOG_FOR_EXAMPLES).should be_empty
    end

    it "keeps the ordinary upper-bound message through UInt32::MAX" do
      text = rule_text.sub("rules_version: 9", "rules_version: 4294967295")
      list_of_rule_data_problems(rule_data(text), CATALOG_FOR_EXAMPLES).should eq ["amber-review/example: rules_version 4294967295 is above the file's 9"]
    end

    it "reports the full number one above UInt32::MAX within a 1 MiB allocation budget" do
      text = rule_text.sub("rules_version: 9", "rules_version: 4294967296")
      before = GC.stats.total_bytes
      list_of_rule_data_problems(rule_data(text), CATALOG_FOR_EXAMPLES).should eq ["amber-review/example: rules_version 4294967296 is above 9"]
      (GC.stats.total_bytes - before).should be < 1_048_576_u64
    end

    it "reports the full number at Int64::MAX, the largest integer YAML gives" do
      text = rule_text.sub("rules_version: 9", "rules_version: 9223372036854775807")
      list_of_rule_data_problems(rule_data(text), CATALOG_FOR_EXAMPLES).should eq ["amber-review/example: rules_version 9223372036854775807 is above 9"]
    end

    it "reports a number one above Int64::MAX as malformed" do
      text = rule_text.sub("rules_version: 9", "rules_version: 9223372036854775808")
      list_of_rule_data_problems(rule_data(text), CATALOG_FOR_EXAMPLES).should eq ["amber-review/example: rules_version must be a whole number"]
    end

    it "accepts a file at rules_version 1, the lowest a file can carry" do
      text = rule_text.sub("rules_version: 9", "rules_version: 1")
      versioned_rules = rule_data(text).sub("rules_version: 9", "rules_version: 1")
      list_of_rule_data_problems(versioned_rules, CATALOG_FOR_EXAMPLES).should be_empty
    end

    {0_i64, -1_i64, 4_294_967_296_i64, Int64::MAX}.each do |file_version|
      it "names a file whose own rules_version is #{file_version}, outside 1 through UInt32::MAX" do
        versioned_rules = rule_data(rule_text).sub("rules_version: 9", "rules_version: #{file_version}")
        list_of_rule_data_problems(versioned_rules, CATALOG_FOR_EXAMPLES).should eq ["rules_version: #{file_version} is not from 1 through 4294967295"]
      end
    end

    it "names a file whose own rules_version is one above Int64::MAX" do
      versioned_rules = rule_data(rule_text).sub("rules_version: 9", "rules_version: 9223372036854775808")
      list_of_rule_data_problems(versioned_rules, CATALOG_FOR_EXAMPLES).should eq ["rules_version: missing or not a number"]
    end

    it "distinguishes a quoted number from a missing version" do
      text = rule_text.sub("rules_version: 9", %(rules_version: "1"))
      list_of_rule_data_problems(rule_data(text), CATALOG_FOR_EXAMPLES).should eq ["amber-review/example: rules_version must be a whole number"]
    end

    it "reports a fractional version" do
      text = rule_text.sub("rules_version: 9", "rules_version: 1.5")
      list_of_rule_data_problems(rule_data(text), CATALOG_FOR_EXAMPLES).should eq ["amber-review/example: rules_version must be a whole number"]
    end

    it "reports an explicit null as a malformed version" do
      text = rule_text.sub("rules_version: 9", "rules_version: null")
      list_of_rule_data_problems(rule_data(text), CATALOG_FOR_EXAMPLES).should eq ["amber-review/example: rules_version must be a whole number"]
    end

    it "names an advisory rule with no becomes_enforced_when" do
      text = rule_text.sub("enforced_from: enforced", "enforced_from: advisory")
      list_of_rule_data_problems(rule_data(text), CATALOG_FOR_EXAMPLES).should eq ["amber-review/example: advisory without becomes_enforced_when"]
    end

    it "names an enforced rule that still has becomes_enforced_when" do
      text = rule_text(extra: "    becomes_enforced_when: \"later\"\n")
      list_of_rule_data_problems(rule_data(text), CATALOG_FOR_EXAMPLES).should eq ["amber-review/example: enforced but still has becomes_enforced_when"]
    end

    it "names a ci rule with a program but no command" do
      text = rule_text.sub("kind: line_regex\n      pattern: '\\bnot_nil!'", "kind: ci\n      program: check_example")
      list_of_rule_data_problems(rule_data(text), CATALOG_FOR_EXAMPLES).should eq ["amber-review/example: a ci rule needs check.command"]
    end

    it "accepts a fail_on_parent ci rule with no command, which pre-review runs as prepare-pull-request step 6" do
      text = rule_text.sub("kind: line_regex\n      pattern: '\\bnot_nil!'", "kind: ci\n      program: fail_on_parent")
      list_of_rule_data_problems(rule_data(text), CATALOG_FOR_EXAMPLES).should be_empty
    end

    it "names an unknown check kind" do
      text = rule_text.sub("kind: line_regex", "kind: grep")
      list_of_rule_data_problems(rule_data(text), CATALOG_FOR_EXAMPLES).should eq ["amber-review/example: check kind is \"grep\""]
    end
  end

  context "just past the boundary: the catalog and the rules disagree" do
    it "names a rule whose catalog section is missing" do
      list_of_rule_data_problems(rule_data(rule_text), "# Patterns\n\nRule: `amber-review/example`.\n").should eq(
        ["amber-review/example: defect-patterns.md has no section #example-pattern"])
    end

    it "names a catalog rule id that is not in the rule data" do
      catalog = CATALOG_FOR_EXAMPLES + "Also `amber-review/gone`.\n"
      list_of_rule_data_problems(rule_data(rule_text), catalog).should eq ["defect-patterns.md names amber-review/gone, which is not a rule"]
    end

    it "names a page section that no rule links" do
      list_of_rule_data_problems(rule_data(rule_text), CATALOG_FOR_EXAMPLES + "\n## Orphan pattern\n").should eq(
        ["defect-patterns.md section #orphan-pattern has no rule"])
    end

    it "names a table row whose rule does not link its section" do
      text = rule_text.sub("docs/contributing/defect-patterns.md#example-pattern", "amber #2000")
      catalog = "# Patterns\n\n| [Example pattern](#example-pattern) | `amber-review/example` |\n\n## Example pattern\n"
      list_of_rule_data_problems(rule_data(text), catalog).should eq(
        ["defect-patterns.md section #example-pattern has no rule",
         "defect-patterns.md row #example-pattern names amber-review/example, whose source does not link that section"])
    end

    it "names a cataloged rule the page never mentions" do
      list_of_rule_data_problems(rule_data(rule_text), "# Patterns\n\n## Example pattern\n").should eq ["defect-patterns.md does not name amber-review/example"]
    end
  end

  context "when the data is missing its top-level fields" do
    it "names a missing rules_version" do
      list_of_rule_data_problems("rules: []\n", CATALOG_FOR_EXAMPLES).should eq ["rules_version: missing or not a number"]
    end

    it "names a missing rules list" do
      list_of_rule_data_problems("rules_version: 9\n", CATALOG_FOR_EXAMPLES).should eq ["rules: missing or not a list"]
    end
  end
end
