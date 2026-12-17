# frozen_string_literal: true

# ruby scripts/check_floor_build_reach_test.rb
require "minitest/autorun"
require "stringio"
require "tmpdir"
require "fileutils"
require_relative "check_floor_build_reach"

class FloorBuildReachTest < Minitest::Test
  def plants(text)
    FloorBuildReach.targets_in("src/a.cr", text).map { |target| [target.line_number, target.description, target.alternative_group] }
  end

  def test_the_then_branch_of_a_below_tag_is_planted_and_its_else_is_not
    text = <<~CRYSTAL
      {% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
        def old_reader : Int32
          1
        end
      {% else %}
        def new_reader : Int32
          2
        end
      {% end %}
    CRYSTAL
    assert_equal [[3, "def old_reader : Int32", nil]], plants(text)
  end

  def test_the_else_branch_of_an_at_or_above_tag_is_planted_and_its_then_is_not
    text = <<~CRYSTAL
      def closing? : Bool
        {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
          @readers.requested?
        {% else %}
          @wants_close
        {% end %}
      end
    CRYSTAL
    assert_equal [[5, "code: @wants_close", nil]], plants(text)
  end

  def test_the_elsif_and_else_branches_of_an_at_or_above_tag_are_alternatives
    text = <<~CRYSTAL
      {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
        processor.process_connection(connection)
      {% elsif HTTP::Server::RequestProcessor.methods.any? { |method| method.name == "process" } %}
        processor.process(connection)
      {% else %}
        processor.process(connection, connection)
      {% end %}
    CRYSTAL
    found = plants(text)
    assert_equal [4, 6], found.map(&:first)
    assert_equal 1, found.map(&:last).uniq.size
    refute_nil found.first.last
  end

  def test_an_expression_tag_plants_on_the_else_line
    text = <<~CRYSTAL
      processor = {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
                    RequestLoop.new(handler)
                  {% else %}
                    HTTP::Server::RequestProcessor.new(handler)
                  {% end %}
    CRYSTAL
    assert_equal [[4, "code: HTTP::Server::RequestProcessor.new(handler)", nil]], plants(text)
  end

  def test_a_below_tag_inside_an_at_or_above_branch_is_hidden_from_crystal_1_20
    text = <<~CRYSTAL
      {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
        def reader : Int32
          {% if compare_versions(Crystal::VERSION, "1.22.3") < 0 %}
            patched
          {% end %}
          1
        end
      {% end %}
    CRYSTAL
    assert_empty plants(text)
  end

  def test_a_below_1_22_3_tag_counts_as_below_1_22
    text = %({% if compare_versions(Crystal::VERSION, "1.22.3") < 0 %}\n  patched\n{% end %}\n)
    assert_equal [[2, "code: patched", nil]], plants(text)
  end

  # The version line is 1.22: 1.21.x and 1.23.x tags do not decide what Crystal 1.20 compiles here.
  def test_only_a_1_22_version_decides_a_region
    %w[1.21.9 1.23.0 1.16.0].each do |version|
      text = %({% if compare_versions(Crystal::VERSION, "#{version}") < 0 %}\n  other\n{% end %}\n)
      assert_empty plants(text), version
    end
  end

  def test_other_tags_inside_a_region_stay_in_it
    text = <<~CRYSTAL
      {% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
        module HTTP
          MAP = {% if compare_versions(Crystal::VERSION, "1.16.0") >= 0 %}
            {%
              table = [1, 2]
            %}
            Slice(UInt8).literal({{ table.splat }})
          {% else %}
            Slice.new(2)
          {% end %}
        end
      {% end %}
    CRYSTAL
    assert_equal [[3, "constant MAP", nil]], plants(text)
  end

  def test_a_macro_statement_over_several_lines_is_no_plant_site
    text = <<~CRYSTAL
      {% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
        {%
          names = ["a"]
        %}
        patched
      {% end %}
    CRYSTAL
    assert_equal [[5, "code: patched", nil]], plants(text)
  end

  def test_a_tree_with_no_region_fails_before_any_build
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "src"))
      File.write(File.join(root, "src/a.cr"), "def a\nend\n")
      out = StringIO.new
      assert_equal 1, FloorBuildReach.run("/nonexistent/crystal", FloorBuildReach::ENTRY, out, root)
      assert_equal "no code below Crystal 1.22 found in src/; the region finder needs checking\n", out.string
    end
  end

  def test_an_escaped_tag_is_macro_output_not_a_region
    text = <<~CRYSTAL
      macro check
        \\{% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
          escaped
        \\{% end %}
      end
    CRYSTAL
    assert_empty plants(text)
  end

  def test_a_def_with_a_signature_over_several_lines_is_planted_after_it
    text = <<~CRYSTAL
      {% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
        private def process_with(deadline : Deadline,
                                 connection : IO) : Nil
          connection.close
        end
      {% end %}
    CRYSTAL
    assert_equal [[4, "private def process_with(deadline : Deadline,", nil]], plants(text)
  end

  def test_unbalanced_tags_are_refused
    error = assert_raises(ArgumentError) { plants(%({% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}\nx\n)) }
    assert_equal "1 macro tag(s) never closed", error.message
    error = assert_raises(ArgumentError) { plants("x\n{% end %}\n") }
    assert_equal "line 2: {% end %} with no open tag", error.message
    error = assert_raises(ArgumentError) { plants("{% else %}\n") }
    assert_equal "line 1: {% else %} with no open tag", error.message
  end

  def test_a_1_22_check_the_finder_cannot_read_is_refused
    {
      %({% unless compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}\nx\n{% end %}\n) =>
        %(line 1: write a 1.22 check as {% if compare_versions(Crystal::VERSION, "1.22.N") < 0 %} or >= 0, alone in its tag; ) +
        %(got {% unless compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}),
      %({% if compare_versions(Crystal::VERSION, "1.22.0") <= 0 %}\nx\n{% end %}\n) =>
        %(line 1: write a 1.22 check as {% if compare_versions(Crystal::VERSION, "1.22.N") < 0 %} or >= 0, alone in its tag; ) +
        %(got {% if compare_versions(Crystal::VERSION, "1.22.0") <= 0 %}),
      %({% if flag?(:darwin) %}\nx\n{% elsif compare_versions(Crystal::VERSION, "1.22.0") < 0 %}\ny\n{% end %}\n) =>
        %(line 3: write a 1.22 check as {% if compare_versions(Crystal::VERSION, "1.22.N") < 0 %} or >= 0, alone in its tag; ) +
        %(got {% elsif compare_versions(Crystal::VERSION, "1.22.0") < 0 %})
    }.each do |text, message|
      error = assert_raises(ArgumentError) { plants(text) }
      assert_equal message, error.message
    end
    # A value, not a branch: `{{ }}` decides no region.
    assert_empty plants(%(DEFLATE = {{ compare_versions(Crystal::VERSION, "1.22.0") >= 0 }}\n))
  end

  def refusal(text)
    assert_raises(ArgumentError) { plants(text) }.message
  end

  def test_reversed_arguments_and_an_unspaced_check_are_refused
    expected_start = %(line 1: write a 1.22 check as {% if compare_versions(Crystal::VERSION, "1.22.N") < 0 %} or >= 0, alone in its tag; got )
    assert_equal expected_start + %({% if compare_versions("1.22.0", Crystal::VERSION) > 0 %}),
                 refusal(%({% if compare_versions("1.22.0", Crystal::VERSION) > 0 %}\nx\n{% end %}\n))
    assert_equal expected_start + %({% if compare_versions(Crystal::VERSION,"1.22.0")<0 %}),
                 refusal(%({% if compare_versions(Crystal::VERSION,"1.22.0")<0 %}\nx\n{% end %}\n))
    assert_equal expected_start + %({% if compare_versions( Crystal::VERSION, "1.22.0" ) < 0 %}),
                 refusal(%({% if compare_versions( Crystal::VERSION, "1.22.0" ) < 0 %}\nx\n{% end %}\n))
  end

  # A file whose only 1.22 check is unspaced is still read, so the refusal reaches it.
  def test_a_file_with_only_an_unspaced_check_is_read
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "src"))
      File.write(File.join(root, "src/a.cr"), %({% if compare_versions(Crystal::VERSION,"1.22.0")<0 %}\nx\n{% end %}\n))
      assert_raises(ArgumentError) { FloorBuildReach.targets(root) }
    end
  end

  def test_a_branch_body_on_a_1_22_tag_line_is_refused
    {
      %({% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %} patched {% end %}\n) => 1,
      %({% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}\n  patched {% end %}\n) => 2,
      %({% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}\n  new\n{% else %} patched\n{% end %}\n) => 3
    }.each do |text, line_number|
      body_line = text.lines[line_number - 1].strip
      assert_equal "line #{line_number}: put the body of a 1.22 branch on its own lines; got #{body_line}", refusal(text)
    end
    # Code before an opening tag is the expression the tag gives a value to.
    assert_equal [[2, "code: old", nil]],
                 plants(%(value = {% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}\n  old\n{% end %}\n))
    # A tag of another condition on one line inside a region is not a 1.22 tag.
    assert_equal [[2, "code: x = {% if flag?(:darwin) %} 1 {% else %} 2 {% end %}", nil]],
                 plants(%({% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}\n  x = {% if flag?(:darwin) %} 1 {% else %} 2 {% end %}\n{% end %}\n))
  end

  def test_each_constant_in_a_region_gets_a_plant_and_a_region_with_one_gets_no_first_line_plant
    text = <<~CRYSTAL
      {% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
        module HTTP
          MAX_SIZE = 3
          MAP = {% if flag?(:darwin) %}
            1
          {% end %}
          SIZE == 3
        end
      {% end %}
    CRYSTAL
    assert_equal [[3, "constant MAX_SIZE", nil], [4, "constant MAP", nil]], plants(text)
    targets = FloorBuildReach.targets_in("src/a.cr", text)
    assert_equal %w[MAX_SIZE MAP], targets.map(&:constant)
  end

  def test_a_private_a_camel_case_and_a_one_line_module_constant_get_constant_plants
    {
      "  private MAP = 1\n" => "MAP",
      "  Map = 1\n" => "Map",
      "  module HTTP; MAP = 1; end\n" => "MAP"
    }.each do |definition, name|
      text = %({% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}\n#{definition}{% end %}\n)
      assert_equal [[2, "constant #{name}", nil]], plants(text), definition
      assert_equal definition.sub(name, "#{name}_AMBER_FLOOR_PROBE_1"),
                   FloorBuildReach.planted(definition, 1, 1, name), definition
    end
    # A comparison, a match and a hash arrow are no definitions.
    %w[== =~ =>].each do |operator|
      text = %({% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}\n  Map #{operator} 1\n{% end %}\n)
      assert_equal [[2, "code: Map #{operator} 1", nil]], plants(text), operator
    end
  end

  def in_region(line)
    %({% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}\n#{line}\n{% end %}\n)
  end

  def test_a_namespaced_definition_plants_its_name_and_is_reached_with_or_without_the_namespace
    assert_equal [[2, "constant HTTP::MAP", nil]], plants(in_region("  HTTP::MAP = 1"))
    assert_equal "  HTTP::MAP_AMBER_FLOOR_PROBE_2 = 1\n  HTTP::MAP\n",
                 FloorBuildReach.planted("  HTTP::MAP = 1\n  HTTP::MAP\n", 1, 2, "HTTP::MAP")
    target = FloorBuildReach::Target.new("src/a.cr", 2, "constant HTTP::MAP", nil, "HTTP::MAP")
    assert FloorBuildReach.reached?("Error: undefined constant HTTP::MAP", target, 2)
    assert FloorBuildReach.reached?("Error: undefined constant MAP", target, 2)
    refute FloorBuildReach.reached?("Error: undefined constant HTTP::MAPS", target, 2)
  end

  def test_a_constant_plant_renames_the_definition_and_not_another_name_on_its_line
    assert_equal "  module Store; MAP_AMBER_FLOOR_PROBE_3 = 1; end\n",
                 FloorBuildReach.planted("  module Store; MAP = 1; end\n", 1, 3, "MAP")
    assert_equal "  check MAP; MAP_AMBER_FLOOR_PROBE_3 = 1\n",
                 FloorBuildReach.planted("  check MAP; MAP = 1\n", 1, 3, "MAP")
    assert_equal "  check(MAP == 1); MAP_AMBER_FLOOR_PROBE_3 = 1\n",
                 FloorBuildReach.planted("  check(MAP == 1); MAP = 1\n", 1, 3, "MAP")
  end

  def test_a_local_with_a_capital_inside_its_name_is_no_definition
    assert_equal [[2, "code: fooBar = 1", nil]], plants(in_region("  fooBar = 1"))
  end

  def test_a_typed_default_is_no_definition
    assert_equal [[3, "def read(size : Int32 = 1, mode : Symbol | Nil = nil)", nil]],
                 plants(in_region("  def read(size : Int32 = 1, mode : Symbol | Nil = nil)\n    size\n  end"))
  end

  def test_a_1_22_check_split_over_two_lines_is_refused_where_it_starts
    text = <<~CRYSTAL
      {% if compare_versions(
              Crystal::VERSION, "1.22.0") < 0 %}
        def old_reader : Int32
          1
        end
      {% end %}
    CRYSTAL
    assert_equal %(line 1: write a 1.22 check on one line, as {% if compare_versions(Crystal::VERSION, "1.22.N") < 0 %} or >= 0; ) +
                 "got a tag that runs to line 2", refusal(text)
    split_read = "{%\n  if Crystal::VERSION.starts_with?(\"1.21\") %}\nx\n{% end %}\n"
    assert_match(/\Aline 1: write a 1\.22 check on one line/, refusal(split_read))
  end

  def test_a_version_read_without_compare_versions_is_refused_with_the_expected_form
    expected_start = %(line 1: write a 1.22 check as {% if compare_versions(Crystal::VERSION, "1.22.N") < 0 %} or >= 0, alone in its tag; got )
    assert_equal expected_start + %({% if Crystal::VERSION.starts_with?("1.21") %}),
                 refusal(%({% if Crystal::VERSION.starts_with?("1.21") %}\nx\n{% end %}\n))
    assert_equal expected_start + %({% unless Crystal::VERSION == "1.20.0" %}),
                 refusal(%({% unless Crystal::VERSION == "1.20.0" %}\nx\n{% end %}\n))
  end

  # A file whose only version check reads Crystal::VERSION is still read, so the refusal reaches it.
  def test_a_file_with_only_a_version_read_is_read
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "src"))
      File.write(File.join(root, "src/a.cr"), %({% if Crystal::VERSION.starts_with?("1.21") %}\nx\n{% end %}\n))
      assert_raises(ArgumentError) { FloorBuildReach.targets(root) }
    end
  end

  def test_a_version_read_outside_a_condition_and_another_compare_versions_check_are_left_alone
    text = <<~CRYSTAL
      {% if compare_versions(Crystal::VERSION, "1.21.0") >= 0 %}
        raise "needs Crystal 1.22, got \#{Crystal::VERSION}"
        \{% raise "Crystal \#{Crystal::VERSION} changed it" %}
        VERSION_TEXT = {{ Crystal::VERSION }}
      {% end %}
    CRYSTAL
    assert_empty plants(text)
  end

  def test_a_record_an_alias_and_an_enum_get_type_plants_and_no_first_line_plant
    text = <<~CRYSTAL
      {% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
        module HTTP
          record Point, x : Int32 = 0
          private alias Slots = Array(Point)
          enum Mode
            Fast = 1
            Slow
          end
        end
      {% end %}
    CRYSTAL
    assert_equal [[3, "record Point", nil], [4, "alias Slots", nil], [5, "enum Mode", nil]], plants(text)
    targets = FloorBuildReach.targets_in("src/a.cr", text)
    assert_equal [%w[Point record], %w[Slots alias], %w[Mode enum]], targets.map { |target| [target.constant, target.type_keyword] }
  end

  def test_a_one_line_enum_ends_on_its_line_and_an_enum_with_no_end_at_its_indentation_is_refused
    one_line = in_region("  enum Mode; Fast; Slow; end\n  MAX = 3")
    assert_equal [[2, "enum Mode", nil], [3, "constant MAX", nil]], plants(one_line)
    unended = in_region("  enum Mode\n    Fast = 1\n    end\n  MAX = 3")
    assert_equal "line 2: no `end` at the enum's indentation in its region; indent the enum's `end` like its `enum` line",
                 refusal(unended)
  end

  def test_a_method_in_an_enum_gets_its_own_plant_and_its_members_none
    text = <<~CRYSTAL
      {% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
        enum Mode
          Fast = 1
          Slow

          def fast? : Bool
            self == Fast
          end
        end
        MAX = 3
      {% end %}
    CRYSTAL
    assert_equal [[2, "enum Mode", nil], [7, "def fast? : Bool", nil], [10, "constant MAX", nil]], plants(text)
  end

  def test_a_multi_line_statement_that_only_reads_the_version_is_skipped_and_a_split_condition_is_refused
    text = <<~CRYSTAL
      {% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
        {%
          raise "needs Crystal 1.22, got \#{Crystal::VERSION}"
        %}
        patched
      {% end %}
    CRYSTAL
    assert_equal [[5, "code: patched", nil]], plants(text)
    split_unless = "{%-\n  unless Crystal::VERSION == \"1.20.0\" %}\nx\n{% end %}\n"
    assert_equal %(line 1: write a 1.22 check on one line, as {% if compare_versions(Crystal::VERSION, "1.22.N") < 0 %} or >= 0; ) +
                 "got a tag that runs to line 2", refusal(split_unless)
  end

  def test_a_class_or_struct_alone_in_a_region_gets_a_type_plant_and_no_first_line_plant
    text = <<~CRYSTAL
      {% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
        class Store
          include Enumerable(Int32)
        end
        private abstract struct HTTP::Slot
        end
      {% end %}
    CRYSTAL
    assert_equal [[2, "class Store", nil], [5, "struct HTTP::Slot", nil]], plants(text)
    targets = FloorBuildReach.targets_in("src/a.cr", text)
    assert_equal [%w[Store class], %w[HTTP::Slot struct]], targets.map { |target| [target.constant, target.type_keyword] }
    assert_equal "  class Store_AMBER_FLOOR_PROBE_1\n", FloorBuildReach.planted("  class Store\n", 1, 1, "Store", "class")
  end

  def test_a_class_in_a_region_with_a_def_gets_no_plant_of_its_own
    text = <<~CRYSTAL
      {% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
        class Store
          def size : Int32
            1
          end
        end
      {% end %}
    CRYSTAL
    assert_equal [[4, "def size : Int32", nil]], plants(text)
  end

  def test_a_slash_that_shares_its_line_with_a_second_statement_is_refused
    message = "a `/` and a `;` share this line; put each statement on its own line"
    [
      %(  line.matches? /"#/; LIM2 = 4),
      %(  half = size.not_nil! / 2; LIMIT = 3),
      %(  half = ready? / 2; LIMIT = 3),
      %(  R = /"/; MAP = 1),
      %(  ratio = total / count; MAX = 3),
      %(  MAX = size / 2 # LIMIT; 3)
    ].each do |line|
      assert_equal "line 2: #{message}; got #{line.strip}", refusal(in_region(line)), line
    end
  end

  def test_a_slash_inside_a_string_a_char_or_a_comment_and_a_slash_alone_are_read
    assert_equal [[2, "constant Y", nil]], plants(in_region(%(  x = "a/b"; Y = 1)))
    assert_equal [[2, "constant Y", nil]], plants(in_region(%(  x = '/'; Y = 1)))
    assert_equal [[2, "constant Y", nil]], plants(in_region(%(  x = "a\\"/"; Y = 1)))
    assert_equal [[2, "code: # a/b; c", nil]], plants(in_region(%(  # a/b; c)))
    assert_equal [[2, "constant MAX", nil]], plants(in_region(%(  MAX = size / 2 # LIMIT = 3)))
    assert_equal [[2, "constant LIMIT", nil]], plants(in_region(%(  LIMIT = 3; half = size / 2)))
  end

  def test_a_regex_hides_nothing_after_it_on_a_line_with_one_statement
    assert_equal [[2, "constant X", nil]], plants(in_region(%(  X = /"#/)))
    assert_equal [[2, "constant X", nil]], plants(in_region(%(  X = /a\\/"b/)))
    assert_equal %(ok = !//.matches?(x)), FloorBuildReach.code_only(%(ok = !/"#/.matches?(x)))
    assert_equal %(ok = x ? // : y), FloorBuildReach.code_only(%(ok = x ? /"#/ : y))
    assert_equal %(half = size.not_nil! / 2 ), FloorBuildReach.code_only(%(half = size.not_nil! / 2 # "))
    %w[when return if elsif unless then while until and or not].each do |keyword|
      assert_equal %(#{keyword} //.matches?(x)), FloorBuildReach.code_only(%(#{keyword} /"#/.matches?(x))), keyword
    end
  end

  def test_a_type_plant_renames_the_type_and_is_reached_by_any_use
    text = "  record Point, x : Int32\n  Point.new(1)\n"
    assert_equal "  record Point_AMBER_FLOOR_PROBE_2, x : Int32\n  Point.new(1)\n",
                 FloorBuildReach.planted(text, 1, 2, "Point", "record")
    assert_equal "alias Slots_AMBER_FLOOR_PROBE_2 = Array(Slots_AMBER_FLOOR_PROBE_2)\n",
                 FloorBuildReach.planted("alias Slots = Array(Slots)\n", 1, 2, "Slots", "alias")
    assert_equal "private enum Mode_AMBER_FLOOR_PROBE_2\n", FloorBuildReach.planted("private enum Mode\n", 1, 2, "Mode", "enum")
    target = FloorBuildReach::Target.new("src/a.cr", 1, "record Point", nil, "Point", "record", 1..1)
    assert FloorBuildReach.reached?("Error: undefined constant Point", target, 2)
    refute FloorBuildReach.reached?("Error: undefined constant PointSet", target, 2)
    refute FloorBuildReach.reached?("", target, 2)
  end

  # Outputs of `crystal build --no-codegen` for a file planted as in
  # test_a_type_plant_renames_every_use_in_its_region, captured from
  # crystal-alpha 1.22.3 and Crystal 1.20.0 (the same text from both).
  SELF_AND_SIBLING_ONLY = ""
  USE_FROM_ANOTHER_MACRO_EXPANSION = <<~OUTPUT
    Showing last frame. Use --error-trace for full trace.

    In src/a.cr:14:18

     14 | getter store : Store?
                         ^----
    Error: undefined constant Store
  OUTPUT
  OUTSIDE_USE_OF_STORE = <<~OUTPUT
    Showing last frame. Use --error-trace for full trace.

    In src/a.cr:13:1

     13 | Store.new
          ^----
    Error: undefined constant Store
  OUTPUT

  # A def in the region whose body uses the type, called from outside
  # (`Holder.new.make`), after planting `class Store` over lines 1..11;
  # captured from crystal-alpha 1.22.3 and Crystal 1.20.0 (the same text).
  DEF_USE_CALLED_FROM_OUTSIDE = <<~OUTPUT
    Showing last frame. Use --error-trace for full trace.

    In src/a.cr:10:5

     10 | Store.new
          ^----
    Error: undefined constant Store
  OUTPUT

  def test_a_type_plant_leaves_def_lines_and_bodies_as_written
    text = <<~CRYSTAL
      class Store
        def self.build : Store
          Store.new
        end
        abstract def copy : Store
        def size : Int32; Store.count; end
      end
      class Holder
        getter store : Store? = nil

        def make
          Store.new
        end
      end
      Holder.new.make
    CRYSTAL
    planted = FloorBuildReach.planted(text, 1, 7, "Store", "class", 1..14)
    renamed = planted.lines.each_index.reject { |index| planted.lines[index] == text.lines[index] }.map { |index| index + 1 }
    assert_equal [1, 9], renamed
    target = FloorBuildReach::Target.new("src/a.cr", 1, "class Store", nil, "Store", "class", 1..14)
    assert FloorBuildReach.reached?(DEF_USE_CALLED_FROM_OUTSIDE, target, 7)
  end

  def test_a_def_whose_end_is_not_in_the_region_is_refused_when_planted
    text = "class Store\n  def build : Store\n    Store.new\nend\n"
    error = assert_raises(ArgumentError) { FloorBuildReach.planted(text, 1, 7, "Store", "class", 1..4) }
    assert_equal "line 2: no `end` at the def's indentation in its region", error.message
  end

  def test_a_type_plant_renames_the_bare_name_and_refuses_the_name_behind_a_namespace_in_its_region
    assert_equal "class Store_AMBER_FLOOR_PROBE_3\n  getter parent : Store_AMBER_FLOOR_PROBE_3?\n  getter set : StoreSet?\nend\n",
                 FloorBuildReach.planted("class Store\n  getter parent : Store?\n  getter set : StoreSet?\nend\n", 1, 3, "Store", "class", 1..4)
    [
      ["class Store\n  getter root : ::Store?\nend\n", "line 2: write `Store` without a namespace inside the region that defines it; got getter root : ::Store?"],
      ["class Store\n  getter io : IO::Store?\nend\n", "line 2: write `Store` without a namespace inside the region that defines it; got getter io : IO::Store?"],
      ["class Store\n  def self.build : Amber::Store\n    new\n  end\nend\n", "line 2: write `Store` without a namespace inside the region that defines it; got def self.build : Amber::Store"],
      ["class Store\n  def make\n    Amber::Store.new\n  end\nend\n", "line 3: write `Store` without a namespace inside the region that defines it; got Amber::Store.new"],
      ["class HTTP::Store\nend\n", "line 1: write `Store` without a namespace inside the region that defines it; got class HTTP::Store"],
      ["class Store\n  NAME = \"IO::Store\"\nend\n", "line 2: write `Store` without a namespace inside the region that defines it; got NAME = \"IO::Store\""],
      ["class Store\n  # see ::Store\nend\n", "line 2: write `Store` without a namespace inside the region that defines it; got # see ::Store"],
    ].each do |text, message|
      error = assert_raises(ArgumentError) { FloorBuildReach.planted(text, 1, 3, text[/class ([\w:]+)/, 1], "class", 1..text.lines.size) }
      assert_equal message, error.message
    end
    assert_equal "class Store_AMBER_FLOOR_PROBE_3\n  getter set : IO::StoreSet?\n  getter mine : MyStore?\n  NAME = \"IO::StoreSet # ::Stores\"\nend\n",
                 FloorBuildReach.planted("class Store\n  getter set : IO::StoreSet?\n  getter mine : MyStore?\n  NAME = \"IO::StoreSet # ::Stores\"\nend\n", 1, 3, "Store", "class", 1..5)
  end

  def test_a_namespaced_use_the_compiler_types_inside_a_string_a_macro_or_after_a_slash_symbol_is_refused
    [
      ["  @@label = \"\#{Amber::Point.new(1)}\"\n", "write `Point` without a namespace"],
      ["puts \"\#{Amber::Point.new(1)}\"\n", "write `Point` without a namespace"],
      ["  getter a : {{ \"Amber::Point\".id }}?\n", "write `Point` without a namespace"],
      ["  @@a = 1.responds_to?(:/) ? Amber::Point.new(1) : nil\n", "write `Point` without a namespace"],
      ["  getter a : Amber::{{ POINT_NAME.id }}?\n", "a namespace followed by a macro expression; write the type name out"],
      ["  getter a : Amber:: Point?\n", "write `Point` without a namespace"],
      ["  getter a : Amber:: {{ POINT_NAME.id }}?\n", "a namespace followed by a macro expression; write the type name out"],
    ].each do |line, refusal|
      text = "record Point, x : Int32\nclass Holder\n#{line}end\n"
      error = assert_raises(ArgumentError) { FloorBuildReach.planted(text, 1, 5, "Point", "record", 1..4) }
      expected = refusal.start_with?("write") ? "#{refusal} inside the region that defines it" : refusal
      assert_equal "line 3: #{expected}; got #{line.strip}", error.message
    end
  end

  # Outputs for `record Point` under `module Amber` / `module HTTP` with a
  # sibling's bare `getter a : Point?`, planted over its region, captured
  # from crystal-alpha 1.22.3 and Crystal 1.20.0 (the same text): no use
  # outside the region, then an outside `Amber::HTTP::Point.new(1)`.
  BARE_SELF_REFERENCES_ONLY = ""
  QUALIFIED_OUTSIDE_USE = <<~OUTPUT
    Showing last frame. Use --error-trace for full trace.

    In src/a.cr:9:1

     9 | Amber::HTTP::Point.new(1)
         ^-----------------
    Error: undefined constant Amber::HTTP::Point
  OUTPUT

  def test_a_qualified_self_reference_is_refused_whatever_namespaces_close_before_the_region
    layouts = [
      "module Amber\n  class Foo\n  end\n\n  {% if compare_versions(Crystal::VERSION, \"1.22.0\") < 0 %}\n    record Point, x : Int32\n\n    class Holder\n      getter a : Amber::Point?\n    end\n  {% end %}\nend\n",
      "module Amber\n  struct Wire; end\n\n  {% if compare_versions(Crystal::VERSION, \"1.22.0\") < 0 %}\n    record Point, x : Int32\n\n    class Holder\n      getter a : ::Amber::Point?\n    end\n  {% end %}\nend\n",
      "module Amber\n  class A\n    module B\n    end\n  end\n\n  {% if compare_versions(Crystal::VERSION, \"1.22.0\") < 0 %}\n    record Point, x : Int32\n\n    class Holder\n      getter a : Amber::Point?\n    end\n  {% end %}\nend\n",
      "class Amber\n  class Gone\n  end\n\n  {% if compare_versions(Crystal::VERSION, \"1.22.0\") < 0 %}\n    record Point, x : Int32\n\n    class Holder\n      getter a : Amber::Point?\n    end\n  {% end %}\nend\n",
    ]
    layouts.each do |text|
      point = FloorBuildReach.targets_in("src/a.cr", text).find { |target| target.constant == "Point" }
      line = text.lines.index { |each| each.include?("getter a") } + 1
      error = assert_raises(ArgumentError) do
        FloorBuildReach.planted(text, point.line_number, 5, point.constant, point.type_keyword, point.region_lines)
      end
      assert_equal "line #{line}: write `Point` without a namespace inside the region that defines it; got #{text.lines[line - 1].strip}", error.message
    end

    text = <<~CRYSTAL
      module Amber
        module HTTP
          {% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
            record Point, x : Int32

            class Sibling
              getter a : Point?
            end
          {% end %}
        end
      end
    CRYSTAL
    point = FloorBuildReach.targets_in("src/a.cr", text).find { |target| target.constant == "Point" }
    planted = FloorBuildReach.planted(text, point.line_number, 5, point.constant, point.type_keyword, point.region_lines)
    assert_equal text.gsub("record Point,", "record Point_AMBER_FLOOR_PROBE_5,").gsub(": Point?", ": Point_AMBER_FLOOR_PROBE_5?"), planted
    out = StringIO.new
    FloorBuildReach.report([[point, FloorBuildReach.reached?(BARE_SELF_REFERENCES_ONLY, point, 5), "the build passed"]], out)
    assert_equal "MISSED  src/a.cr:4 record Point (the build passed)\n1 plants, 1 missed\n", out.string
    out = StringIO.new
    FloorBuildReach.report([[point, FloorBuildReach.reached?(QUALIFIED_OUTSIDE_USE, point, 5), nil]], out)
    assert_equal "reached src/a.cr:4 record Point\n1 plants, 0 missed\n", out.string
  end

  # Outputs for `class Store` and `class Holder` in one region, where
  # Holder declares `getter store : Store? = nil` and only `Holder.new` is
  # outside the region, planting each in turn. Captured from Crystal 1.20.0
  # and from crystal-alpha 1.22.3 with the condition swapped to
  # `{% if true %}` on the same lines (the same text).
  STORE_PLANTED_HOLDER_USED = ""
  HOLDER_PLANTED_HOLDER_USED = <<~OUTPUT
    Showing last frame. Use --error-trace for full trace.

    In src/a.cr:9:1

     9 | Holder.new
         ^-----
    Error: undefined constant Holder
  OUTPUT

  def test_each_type_plant_needs_a_use_of_its_own_type_from_outside_the_region
    text = <<~CRYSTAL
      {% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
        class Store
        end

        class Holder
          getter store : Store? = nil
        end
      {% end %}
      Holder.new
    CRYSTAL
    store, holder = FloorBuildReach.targets_in("src/a.cr", text)
    assert_equal ["class Store", "class Holder"], [store.description, holder.description]
    results = [[store, FloorBuildReach.reached?(STORE_PLANTED_HOLDER_USED, store, 6), "the build passed"],
               [holder, FloorBuildReach.reached?(HOLDER_PLANTED_HOLDER_USED, holder, 6), nil]]
    out = StringIO.new
    assert_equal 1, FloorBuildReach.report(results, out)
    assert_equal "MISSED  src/a.cr:2 class Store (the build passed)\nreached src/a.cr:5 class Holder\n2 plants, 1 missed\n", out.string
    out = StringIO.new
    assert_equal 0, FloorBuildReach.report([[store, FloorBuildReach.reached?(OUTSIDE_USE_OF_STORE, store, 6), nil], results[1]], out)
    assert_equal "reached src/a.cr:2 class Store\nreached src/a.cr:5 class Holder\n2 plants, 0 missed\n", out.string
  end

  def test_a_class_alone_in_its_region_that_reopens_a_type_defined_elsewhere_is_refused
    region = <<~CRYSTAL
      {% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
        class Server
          include Comparable(Server)
        end
      {% end %}
    CRYSTAL
    error = assert_raises(ArgumentError) do
      FloorBuildReach.targets_in("src/a.cr", region, FloorBuildReach.definitions_in("src/a.cr" => region, "src/b.cr" => "module Web\n  class Server\n  end\nend\n"))
    end
    assert_equal "line 2: class Server reopens a type defined at src/b.cr:2; give its region a `def`, or define the type first in the region", error.message
    error = assert_raises(ArgumentError) do
      FloorBuildReach.targets_in("src/a.cr", region, FloorBuildReach.definitions_in("src/b.cr" => "class Web::Server\nend\n"))
    end
    assert_equal "line 2: class Server reopens a type defined at src/b.cr:1; give its region a `def`, or define the type first in the region", error.message
    error = assert_raises(ArgumentError) do
      FloorBuildReach.targets_in("src/a.cr", region, FloorBuildReach.definitions_in("src/c.cr" => "annotation Server\nend\n"))
    end
    assert_equal "line 2: class Server reopens a type defined at src/c.cr:1; give its region a `def`, or define the type first in the region", error.message
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "src"))
      File.write(File.join(root, "src/a.cr"), region)
      File.write(File.join(root, "src/b.cr"), "struct Server\nend\n")
      error = assert_raises(ArgumentError) { FloorBuildReach.targets(root) }
      assert_equal "line 2: class Server reopens a type defined at src/b.cr:1; give its region a `def`, or define the type first in the region", error.message
    end
    same_file = "class Server\nend\n#{region}"
    error = assert_raises(ArgumentError) { FloorBuildReach.targets_in("src/a.cr", same_file) }
    assert_equal "line 4: class Server reopens a type defined at src/a.cr:1; give its region a `def`, or define the type first in the region", error.message
    error = assert_raises(ArgumentError) { FloorBuildReach.targets_in("src/a.cr", "#{region}\nrecord Server, x : Int32\n") }
    assert_equal "line 2: class Server reopens a type defined at src/a.cr:7; give its region a `def`, or define the type first in the region", error.message

    first = FloorBuildReach.targets_in("src/a.cr", region, FloorBuildReach.definitions_in("src/a.cr" => region, "src/b.cr" => "class ServerSet\nend\n# class Server\n"))
    assert_equal [["class Server", 2]], first.map { |target| [target.description, target.line_number] }
    twice = region.sub("  end\n", "  end\n\n  class Server\n  end\n")
    assert_equal [2, 6], FloorBuildReach.targets_in("src/a.cr", twice).map(&:line_number)
    with_def = region.sub("  end\n", "  end\n\n  def self.make\n    1\n  end\n")
    assert_equal ["def self.make"], FloorBuildReach.targets_in("src/a.cr", with_def, FloorBuildReach.definitions_in("x.cr" => "class Server\nend\n")).map(&:description)
  end

  # A class alone in its region that reopens a type the standard library or
  # a shard defines is refused too: definitions are read from `lib/*/src`
  # and from the compiler's CRYSTAL_PATH folders (`standard_library_folders`).
  def test_a_class_alone_in_its_region_that_reopens_a_standard_library_or_shard_type_is_refused
    reopening = "give its region a `def`, or define the type first in the region"
    region = lambda do |definition|
      "{% if compare_versions(Crystal::VERSION, \"1.22.0\") < 0 %}\n  #{definition}\n    include Comparable(Int32)\n  end\n{% end %}\n"
    end
    Dir.mktmpdir do |root|
      std = File.join(root, "crystal/src")
      app = File.join(root, "app")
      FileUtils.mkdir_p(File.join(std, "http"))
      File.write(File.join(std, "time.cr"), "struct Time\nend\n")
      File.write(File.join(std, "http/request.cr"), "module HTTP\n  class Request\n  end\nend\n")
      FileUtils.mkdir_p(File.join(app, "lib/widgets/src"))
      File.write(File.join(app, "lib/widgets/src/widgets.cr"), "module Widgets\n  class Widget\n  end\nend\n")
      FileUtils.mkdir_p(File.join(app, "src"))
      {
        "struct Time" => "#{std}/time.cr:1",
        "class HTTP::Request" => "#{std}/http/request.cr:2",
        "class Widgets::Widget" => "lib/widgets/src/widgets.cr:2",
      }.each do |definition, defined_at|
        File.write(File.join(app, "src/a.cr"), region.call(definition))
        error = assert_raises(ArgumentError, definition) { FloorBuildReach.targets(app, [std]) }
        assert_equal "line 2: #{definition} reopens a type defined at #{defined_at}; #{reopening}", error.message
      end
      File.write(File.join(app, "src/a.cr"), region.call("class Store"))
      assert_equal [["src/a.cr", 2, "class Store"]], FloorBuildReach.targets(app, [std]).map { |target| [target.path, target.line_number, target.description] }
      File.write(File.join(app, "src/a.cr"), region.call("struct Time"))
      assert_equal [2], FloorBuildReach.targets(app).map(&:line_number), "no standard library folder given"

      compiler = File.join(root, "crystal-env")
      File.write(compiler, "#!/bin/sh\necho \"lib:#{std}:relative/src:#{root}/missing\"\n")
      File.chmod(0o755, compiler)
      assert_equal [std], FloorBuildReach.standard_library_folders(compiler)
      File.write(compiler, "#!/bin/sh\necho lib\n")
      error = assert_raises(ArgumentError) { FloorBuildReach.standard_library_folders(compiler) }
      assert_equal "#{compiler} env CRYSTAL_PATH named no source folder; got \"lib\"", error.message
      File.write(compiler, "#!/bin/sh\necho lib:crystal/src\n")
      error = Dir.chdir(root) { assert_raises(ArgumentError) { FloorBuildReach.standard_library_folders(compiler) } }
      assert_equal "#{compiler} env CRYSTAL_PATH named no source folder; got \"lib:crystal/src\"", error.message
      File.write(compiler, "#!/bin/sh\necho \"lib:#{std}\"\n")
      error = assert_raises(ArgumentError) { FloorBuildReach.run(compiler, FloorBuildReach::ENTRY, StringIO.new, app) }
      assert_equal "line 2: struct Time reopens a type defined at #{std}/time.cr:1; #{reopening}", error.message, "run reads the compiler folders"
    end
  end

  def test_a_percent_literal_or_a_quote_in_an_interpolation_on_a_region_line_is_refused
    percent = "write this percent literal with quotes (\"...\", [\"a\", \"b\"]) or slashes (/.../)"
    quote = "assign the interpolated value to a local on its own line and interpolate the local"
    [
      ["x = %(#); MAX = 3", percent],
      ["NAMES = %w[a b]", percent],
      ["matches = foo %r{a\"b}", percent],
      ["x = %q|a|", percent],
      ["x = %<a>", percent],
      ["x = [%i(a)]", percent],
      ["label = \"\#{'\"'}\"; MAX = 3", quote],
      ["label = \"\#{h[\"a\"]}\"", quote],
      ["label = \"\#{ {1 => 2}[1] + h[\"a\"] }\"", quote],
      ["label = \"rate %(x)\"", percent],
    ].each do |line, message|
      text = "{% if compare_versions(Crystal::VERSION, \"1.22.0\") < 0 %}\n  #{line}\n{% end %}\n"
      error = assert_raises(ArgumentError, line) { FloorBuildReach.targets_in("src/a.cr", text) }
      assert_equal "line 2: #{message}; got #{line}", error.message
    end
    ["half = size % 2", "half = size%(2)", "rest = (a)%(b)", "rest = list[0]%(2)", "label = \"100%\"",
     "label = \"\#{name} \#{count}\"", "label = \"\#{name}\" + 'a'"].each do |line|
      text = "{% if compare_versions(Crystal::VERSION, \"1.22.0\") < 0 %}\n  #{line}\n{% end %}\n"
      assert_equal 1, FloorBuildReach.targets_in("src/a.cr", text).size, line
    end
  end

  # The judge's probes V2 and V2b (#2238): a string whose second line reads
  # `def x` hid the getter after it from the rename, or its `{{` from the
  # macro refusal. The line that opens the string is refused.
  def test_a_string_that_runs_past_its_line_is_refused_where_it_opens
    past = "close this string or regex on the line that opens it, joining one-line strings with `+`; the line " \
           "scanners read each line alone, so text a string, regex or heredoc carries onto later lines (`def x`, `{{`) would be read as code"
    probe = lambda do |getter|
      "module Probe\n  {% if compare_versions(Crystal::VERSION, \"1.22.0\") < 0 %}\n  record Point, x : Int32\n" \
        "  class Holder\n    DOC = \"\n    def x\"\n    #{getter}\n    struct Inner\n    end\n  end\n  {% end %}\nend\n"
    end
    ["getter p : Point? = nil", "getter q : {{ \"Po\".id }}int? = nil"].each do |getter|
      error = assert_raises(ArgumentError, getter) { FloorBuildReach.targets_in("src/probe.cr", probe.call(getter)) }
      assert_equal "line 5: #{past}; got DOC = \"", error.message
    end
    [
      "DOC = \"",
      "DOC = \"a \\\"b",
      "DOC = \"a\\",
      "text = <<-TEXT",
      "text = <<-'TEXT'",
      "puts(<<-TEXT)",
      "ok = x =~ /ab",
    ].each do |line|
      text = "{% if compare_versions(Crystal::VERSION, \"1.22.0\") < 0 %}\n  def make\n    #{line}\n  end\n{% end %}\n"
      error = assert_raises(ArgumentError, line) { FloorBuildReach.targets_in("src/a.cr", text) }
      assert_equal "line 3: #{past}; got #{line}", error.message
    end
    ["DOC = \"def x\"", "DOC = \"a \\\"b\"", "quote = '\"'", "ok = x =~ /\"/", "DOC = \"a\" # \"",
     "shifted = bits << 2", "list << -1", "shifted = bits <<SHIFT", "note = \"<<-TEXT\" # <<-TEXT"].each do |line|
      text = "{% if compare_versions(Crystal::VERSION, \"1.22.0\") < 0 %}\n  #{line}\n{% end %}\n"
      assert_equal 1, FloorBuildReach.targets_in("src/a.cr", text).size, line
    end
    assert_equal ["x = \"\"", nil], FloorBuildReach.code_and_open_literal("x = \"a\"")
    assert_equal ["x = \"\"", "\""], FloorBuildReach.code_and_open_literal("x = \"a")
  end

  def test_a_macro_built_name_or_a_macro_in_a_type_s_region_is_refused_outside_def_bodies
    built = "write the type name out instead of building it with a macro in the region that defines it"
    [
      "  X = {{ (\"Amber::Poi\" + \"nt\").id }}",
      "  getter a : {{ PATH.id }}?",
      "  getter a : {{ NAME.id }}?",
      "  {% a = parse_type(PATH) %}",
      "  getter a : {{ \"Amber::Po\".id }}int?",
      "  abstract def make : {{ NAME.id }}",
    ].each do |line|
      text = "record Point, x : Int32\nclass Holder\n#{line}\nend\n"
      error = assert_raises(ArgumentError, line) { FloorBuildReach.planted(text, 1, 5, "Point", "record", 1..4) }
      assert_equal "line 3: #{built}; got #{line.strip}", error.message
    end
    text = "record Point, x : Int32\nmacro build_point\n  Point.new(1)\nend\n"
    error = assert_raises(ArgumentError) { FloorBuildReach.planted(text, 1, 5, "Point", "record", 1..4) }
    assert_equal "line 2: define this macro outside the version region of a type; got macro build_point", error.message
    text = "record Point, x : Int32\nclass Holder\n  def make\n    {{ NAME.id }}.new(1)\n  end\nend\n"
    assert_equal text.sub("record Point,", "record Point_AMBER_FLOOR_PROBE_5,"), FloorBuildReach.planted(text, 1, 5, "Point", "record", 1..6)
  end

  def test_a_type_plant_renames_every_use_in_its_region
    text = <<~CRYSTAL
      {% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
        class Store
          getter parent : Store?
          include Comparable(Store)
        end
        class Sibling
          getter store : Store?
          getter point : HTTP::Point?
        end
      {% end %}
      {% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
        record HTTP::Point, x : Int32
        class Holder
          getter point : Point?
        end
      {% end %}
      Store.new
      StoreSet.new
    CRYSTAL
    targets = FloorBuildReach.targets_in("src/a.cr", text)
    assert_equal %w[Store Sibling HTTP::Point], targets.map(&:constant)
    store = targets.find { |target| target.constant == "Store" }
    point = targets.find { |target| target.constant == "HTTP::Point" }
    assert_equal 2..9, store.region_lines
    assert_equal 12..15, point.region_lines
    planted = FloorBuildReach.planted(text, store.line_number, 7, store.constant, store.type_keyword, store.region_lines)
    renamed = planted.lines.each_index.select { |index| planted.lines[index] != text.lines[index] }.map { |index| index + 1 }
    assert_equal [2, 3, 4, 7], renamed
    assert_includes planted, "include Comparable(Store_AMBER_FLOOR_PROBE_7)"
    assert_equal "class Store_AMBER_FLOOR_PROBE_7\n  getter set : StoreSet?\nend\n",
                 FloorBuildReach.planted("class Store\n  getter set : StoreSet?\nend\n", 1, 7, "Store", "class", 1..3)
    assert_includes planted, "\nStore.new\nStoreSet.new\n"
    error = assert_raises(ArgumentError) do
      FloorBuildReach.planted(text, point.line_number, 8, point.constant, point.type_keyword, point.region_lines)
    end
    assert_equal "line 12: write `Point` without a namespace inside the region that defines it; got record HTTP::Point, x : Int32", error.message

    refute FloorBuildReach.reached?(SELF_AND_SIBLING_ONLY, store, 7)
    assert FloorBuildReach.reached?(USE_FROM_ANOTHER_MACRO_EXPANSION, store, 7)
    assert FloorBuildReach.reached?(OUTSIDE_USE_OF_STORE, store, 7)
  end

  def test_a_capitalized_assignment_in_a_comment_or_a_string_defines_nothing
    [
      "  # MAX = 3",
      "  raise \"MAX = 3\"",
      "  raise \"a \\\" MAX = 3\"",
      "  separator = '='; label = \"MAX = \#{3}\"",
      "  count = 1 # MAX = 3"
    ].each do |line|
      assert_equal [[2, "code: #{line.strip}", nil]], plants(in_region(line)), line
    end
    assert_equal [[2, "constant MAX", nil]], plants(in_region("  MAX = \"LIMIT = 3\" # OTHER = 4"))
    assert_equal [[2, "constant MAX", nil]], plants(in_region("  mark = '#'; quote = '\\''; MAX = 3"))
  end

  def test_a_capitalized_assignment_the_check_cannot_plant_is_refused
    {
      "  A = 1; B = 2" => "line 2: write one constant definition per line; got A = 1; B = 2",
      "  module Map; Map = 1; end" =>
        "line 2: a module or class on this line has the constant's name Map; define the constant on its own line; " \
        "got module Map; Map = 1; end",
      "  value = MAP = 1" =>
        "line 2: write a constant definition at the start of its line or after `;`, as NAME = value or Ns::NAME = value; " \
        "got value = MAP = 1",
      "  if MAP = 1" =>
        "line 2: write a constant definition at the start of its line or after `;`, as NAME = value or Ns::NAME = value; " \
        "got if MAP = 1"
    }.each do |line, message|
      assert_equal message, refusal(in_region(line)), line
    end
  end

  def test_a_constant_plant_renames_the_definition_and_is_reached_only_by_a_use
    text = "module HTTP\n  MAP = 1\n  MAPPING = 2\nend\n"
    assert_equal "module HTTP\n  MAP_AMBER_FLOOR_PROBE_4 = 1\n  MAPPING = 2\nend\n", FloorBuildReach.planted(text, 2, 4, "MAP")
    target = FloorBuildReach::Target.new("src/a.cr", 2, "constant MAP", nil, "MAP")
    assert FloorBuildReach.reached?("Error: undefined constant HTTP::MAP", target, 4)
    assert FloorBuildReach.reached?("Error: undefined constant MAP\n", target, 4)
    refute FloorBuildReach.reached?("Error: undefined constant HTTP::MAPPING", target, 4)
    refute FloorBuildReach.reached?("", target, 4)
    refute FloorBuildReach.reached?("Error: undefined local variable or method 'amber_floor_probe_4'", target, 4)
  end

  def test_a_plant_goes_on_its_own_line_with_the_line_indentation
    text = "def a\n    body\nend\n"
    assert_equal "def a\n    amber_floor_probe_7\n    body\nend\n", FloorBuildReach.planted(text, 2, 7)
  end

  def test_a_missed_plant_fails_and_a_reached_alternative_covers_its_group
    target = FloorBuildReach::Target
    results = [
      [target.new("src/a.cr", 3, "def reached", nil), true, ""],
      [target.new("src/a.cr", 9, "code: other", 4), false, "the build passed"],
      [target.new("src/a.cr", 11, "code: taken", 4), true, ""]
    ]
    out = StringIO.new
    assert_equal 0, FloorBuildReach.report(results, out)
    assert_includes out.string, "other   src/a.cr:9 code: other"
    assert_includes out.string, "3 plants, 0 missed"

    results << [target.new("src/a.cr", 20, "def unreached", nil), false, "the build passed"]
    out = StringIO.new
    assert_equal 1, FloorBuildReach.report(results, out)
    assert_includes out.string, "MISSED  src/a.cr:20 def unreached (the build passed)"
    assert_includes out.string, "4 plants, 1 missed"
  end

  def test_the_tree_has_a_plant_in_every_file_with_a_below_region
    targets = FloorBuildReach.targets
    paths = targets.map(&:path).uniq
    assert_includes paths, "src/amber/server/close_upgrade_after_failed_body.cr"
    assert_includes paths, "src/amber/http2/dual_protocol_server.cr"
    refute_includes paths, "src/amber/server/request_head_io.cr"
    targets.each do |target|
      line = File.readlines(File.join(FloorBuildReach::ROOT, target.path))[target.line_number - 1]
      refute_match(/\{%/, line, "#{target.path}:#{target.line_number}")
    end
  end
end
