require "file_utils"
require "json"

# Reads the coverage.json that kcov writes, prints the line coverage of src/
# and its lowest-covered files, and fails when the coverage is below the floor
# committed in .coverage-floor.
#
#   crystal run scripts/coverage_report.cr -- COVERAGE_JSON [FLOOR_FILE]
#       [--within PREFIX] [--outside PREFIX]
#   crystal run scripts/coverage_report.cr -- --self-test
#
# --within keeps only the files under PREFIX and --outside drops them (paths
# relative to the repository root, such as src/amber_lsp/), so one kcov run
# can hold two floors.
#
# Exit status: 0 at or above the floor, 1 below it, 2 for unusable input.
# On GitHub Actions the report is also added to the job summary.
module CoverageReport
  FLOOR_FORMAT        = /\A(?:100\.0|[1-9]?[0-9]\.[0-9])\n?\z/
  LOWEST_FILES_SHOWN  = 10_u8
  EXIT_AT_OR_ABOVE    =     0
  EXIT_BELOW_FLOOR    =     1
  EXIT_UNUSABLE_INPUT =     2
  USAGE               = "usage: coverage_report.cr COVERAGE_JSON [FLOOR_FILE] [--within PREFIX] [--outside PREFIX]"

  # Raised for input the report cannot use: a malformed floor, a line count
  # outside 0..UInt32::MAX, more covered lines than lines, or bad arguments.
  class InputError < Exception
  end

  # Reads a line count that kcov writes either as a JSON number or as a string
  # of digits, and refuses any value outside 0..UInt32::MAX.
  module LineCountConverter
    # Reads one count and raises InputError when it is out of range.
    def self.from_json(pull : JSON::PullParser) : UInt32
      location = pull.location
      if pull.kind.int?
        count = pull.read_int
        raise InputError.new("line count #{count} at #{location.join(':')} is outside 0..#{UInt32::MAX}") unless 0 <= count <= UInt32::MAX
        count.to_u32
      else
        text = pull.read_string
        count = text.to_u32?(whitespace: false)
        raise InputError.new("line count #{text.inspect} at #{location.join(':')} is not a whole number in 0..#{UInt32::MAX}") unless count
        count
      end
    end
  end

  # One source file of kcov's report: its path and its covered and total
  # executable lines.
  struct CoveredFile
    include JSON::Serializable

    getter file : String = ""
    @[JSON::Field(converter: CoverageReport::LineCountConverter)]
    getter covered_lines : UInt32 = 0_u32
    @[JSON::Field(converter: CoverageReport::LineCountConverter)]
    getter total_lines : UInt32 = 0_u32

    # Makes a file entry and raises InputError when its counts are impossible.
    def initialize(@file : String, @covered_lines : UInt32, @total_lines : UInt32)
      check_counts
    end

    # Checks the counts of a file read from JSON.
    def after_initialize : Nil
      check_counts
    end

    # Raises InputError when the file claims more covered lines than lines.
    def check_counts : Nil
      raise InputError.new("#{file} has #{covered_lines} covered lines of #{total_lines}") if covered_lines > total_lines
    end

    # Returns the lines the specs never reached.
    def uncovered_lines : UInt32
      total_lines - covered_lines
    end

    # Returns the share of lines covered, in percent; a file with no lines is covered.
    def percent_covered : Float64
      return 100.0 if total_lines.zero?
      covered_lines * 100.0 / total_lines
    end
  end

  # kcov's report: every covered file. Its totals are computed from the files
  # rather than read from kcov's rounded total, so the comparison with the
  # floor keeps full precision.
  struct CoverageSummary
    include JSON::Serializable

    @[JSON::Field(key: "files")]
    getter list_of_files : Array(CoveredFile) = [] of CoveredFile

    # Makes a report from these files.
    def initialize(@list_of_files : Array(CoveredFile))
    end

    # Returns the lines the specs reached, over all files.
    def covered_lines : UInt64
      list_of_files.sum(0_u64, &.covered_lines.to_u64)
    end

    # Returns the executable lines, over all files.
    def total_lines : UInt64
      list_of_files.sum(0_u64, &.total_lines.to_u64)
    end

    # Returns the share of lines covered, in percent; no lines at all counts as 0.
    def percent_covered : Float64
      return 0.0 if total_lines.zero?
      covered_lines * 100.0 / total_lines
    end

    # Returns the files under *within* (when given) and outside *outside* (when
    # given), matched on the path relative to the repository root.
    def select_files(within : String?, outside : String?) : CoverageSummary
      selected = list_of_files.select do |covered_file|
        path = CoverageReport.relative_path(covered_file.file)
        (within.nil? || path.starts_with?(within)) && (outside.nil? || !path.starts_with?(outside))
      end
      CoverageSummary.new(selected)
    end

    # Returns the *limit* files with the lowest coverage, the most uncovered
    # lines first among equals.
    def list_of_lowest_files(limit : UInt8) : Array(CoveredFile)
      list_of_files.sort_by { |covered_file| {covered_file.percent_covered, -covered_file.uncovered_lines.to_i64} }.first(limit)
    end
  end

  # Added before a percentage is cut down to tenths or hundredths, so that a
  # value such as 54.3 stored as a binary fraction (54.29999...) still counts
  # as 543 tenths or 5430 hundredths.
  BINARY_FRACTION_ALLOWANCE = 1e-9

  # Reads a floor written with one decimal place, 0.0 to 100.0.
  def self.read_floor(text : String) : Float64
    raise InputError.new("the floor must be a percentage from 0.0 to 100.0 with one decimal place, such as 54.3 (found #{text.inspect})") unless text.matches?(FLOOR_FORMAT)
    text.strip.to_f64
  end

  # Tells whether a coverage meets a floor: a floor of 54.3 holds while the coverage
  # is 54.3 or higher, compared in tenths.
  def self.meets_floor?(percent_covered : Float64, floor : Float64) : Bool
    (percent_covered * 10 + BINARY_FRACTION_ALLOWANCE).floor >= (floor * 10).round
  end

  # Returns *percent_covered* cut down to hundredths, the precision every
  # message prints, so a printed number never shows more coverage than was measured.
  def self.hundredths(percent_covered : Float64) : Float64
    (percent_covered * 100 + BINARY_FRACTION_ALLOWANCE).floor / 100
  end

  # Returns the floor a measurement supports: its percentage cut down to one decimal.
  def self.floor_for(percent_covered : Float64) : Float64
    (percent_covered * 10 + BINARY_FRACTION_ALLOWANCE).floor / 10
  end

  # Returns the path relative to the current folder, or the path unchanged
  # when it lies elsewhere.
  def self.relative_path(path : String) : String
    root = Dir.current + "/"
    path.starts_with?(root) ? path[root.size..] : path
  end

  # Returns the report in Markdown: the total, the floor when given, and the
  # lowest-covered files.
  def self.report(summary : CoverageSummary, scope : String, floor : Float64?, floor_path : String?) : String
    String.build do |report|
      report << "## Line coverage of " << scope << "\n\n"
      report << "**" << hundredths(summary.percent_covered) << "%** (" << summary.covered_lines << " of " << summary.total_lines << " lines)"
      if floor && floor_path
        report << ", floor " << floor << "% in `" << floor_path << "`"
      end
      report << "\n\n| Lowest-covered file | Lines covered | Coverage |\n|---|---|---|\n"
      summary.list_of_lowest_files(LOWEST_FILES_SHOWN).each do |covered_file|
        report << "| `" << relative_path(covered_file.file) << "` | " << covered_file.covered_lines << " of " << covered_file.total_lines << " | " << covered_file.percent_covered.round(1) << "% |\n"
      end
    end
  end

  # The command line: COVERAGE_JSON, an optional FLOOR_FILE and the scope
  # options. Unknown options, empty prefixes and a third positional argument
  # are refused.
  struct Arguments
    getter coverage_path : String
    getter floor_path : String?
    getter within : String?
    getter outside : String?

    # Holds parsed arguments; `parse` is the way to make one from a command line.
    def initialize(@coverage_path : String, @floor_path : String?, @within : String?, @outside : String?)
    end

    # Parses the command line and raises InputError for anything it refuses.
    def self.parse(arguments : Array(String)) : Arguments
      within : String? = nil
      outside : String? = nil
      list_of_positional_arguments = [] of String
      index = 0
      while index < arguments.size
        argument = arguments[index]
        if argument == "--within" || argument == "--outside"
          prefix = arguments[index + 1]?
          raise InputError.new("#{argument} needs a non-empty path prefix") if prefix.nil? || prefix.empty? || prefix.starts_with?("-")
          if argument == "--within"
            within = prefix
          else
            outside = prefix
          end
          index += 2
        elsif argument.starts_with?("-")
          raise InputError.new("unknown option #{argument}; #{USAGE}")
        else
          list_of_positional_arguments << argument
          index += 1
        end
      end
      raise InputError.new(USAGE) unless 1 <= list_of_positional_arguments.size <= 2
      new(list_of_positional_arguments[0], list_of_positional_arguments[1]?, within, outside)
    end

    # Returns the files the report covers, in words.
    def scope : String
      scope = within || "src/"
      outside_prefix = outside
      outside_prefix ? "#{scope} outside #{outside_prefix}" : scope
    end
  end

  # Runs the report and returns the exit status; the report goes to *output*,
  # problems go to *errors*, and the report is also appended to *summary_path*
  # (GitHub's job summary) when that is a non-empty path.
  def self.run(arguments : Array(String), output : IO = STDOUT, errors : IO = STDERR,
               summary_path : String? = ENV["GITHUB_STEP_SUMMARY"]?) : Int32
    return SelfTest.run(output, errors) if arguments == ["--self-test"]
    parsed = Arguments.parse(arguments)
    summary = CoverageSummary.from_json(File.read(parsed.coverage_path)).select_files(parsed.within, parsed.outside)
    raise InputError.new("#{parsed.coverage_path} lists no files in #{parsed.scope}: kcov saw none of its lines") if summary.list_of_files.empty?
    floor_path = parsed.floor_path
    floor = floor_path ? read_floor(File.read(floor_path)) : nil

    text = report(summary, parsed.scope, floor, floor_path)
    output.puts text
    if summary_path && !summary_path.empty?
      File.write(summary_path, text, mode: "a")
    end
    return EXIT_AT_OR_ABOVE unless floor

    if meets_floor?(summary.percent_covered, floor)
      supported_floor = floor_for(summary.percent_covered)
      if supported_floor > floor
        output.puts "Coverage is above the floor: raise #{floor_path} to #{supported_floor} in this pull request to keep the gain."
      end
      EXIT_AT_OR_ABOVE
    else
      errors.puts "Line coverage #{hundredths(summary.percent_covered)}% (#{summary.covered_lines} of #{summary.total_lines} lines) of #{parsed.scope} is below the floor of #{floor}% in #{floor_path}. Add specs for the lines this change left uncovered."
      EXIT_BELOW_FLOOR
    end
  rescue error : InputError | JSON::ParseException | File::Error | OverflowError | ArgumentError
    errors.puts "coverage_report: #{error.message}"
    EXIT_UNUSABLE_INPUT
  end

  # Boundary checks of the floor rule, the line counts and the command line,
  # run in CI before every report.
  module SelfTest
    # Runs every check and returns 0 when all pass, 1 otherwise.
    def self.run(output : IO, errors : IO) : Int32
      list_of_failures = [] of String
      check = ->(description : String, passed : Bool) { list_of_failures << description unless passed }
      refuses = ->(expected_message : String, action : Proc(Nil)) do
        begin
          action.call
          false
        rescue error : InputError
          error.message.to_s.includes?(expected_message)
        rescue Exception
          false
        end
      end

      # The floor rule.
      check.call("a coverage equal to the floor meets it", CoverageReport.meets_floor?(54.3, 54.3))
      check.call("a coverage just above the floor meets it", CoverageReport.meets_floor?(54.39, 54.3))
      check.call("a coverage one hundredth below the floor misses it", !CoverageReport.meets_floor?(54.29, 54.3))
      check.call("a floor of 0.0 is met by no coverage at all", CoverageReport.meets_floor?(0.0, 0.0))
      check.call("a floor of 100.0 is met by full coverage", CoverageReport.meets_floor?(100.0, 100.0))
      check.call("a floor of 100.0 is missed by 99.99", !CoverageReport.meets_floor?(99.99, 100.0))
      check.call("the supported floor cuts down, never up", CoverageReport.floor_for(54.38) == 54.3)
      check.call("printed percentages cut down, never up", CoverageReport.hundredths(94.299) == 94.29)
      check.call("no coverage prints as 0.0", CoverageReport.hundredths(0.0) == 0.0)
      check.call("full coverage prints as 100.0", CoverageReport.hundredths(100.0) == 100.0)

      # The floor file.
      check.call("the smallest floor 0.0 is read", CoverageReport.read_floor("0.0\n") == 0.0)
      check.call("the largest floor 100.0 is read", CoverageReport.read_floor("100.0") == 100.0)
      ["-0.1", "100.1", "54", "54.30", "", "abc", "54.3\n\n"].each do |text|
        check.call("the floor #{text.inspect} is refused", refuses.call("one decimal place", -> { CoverageReport.read_floor(text); nil }))
      end

      # Line counts: both kcov forms, the edges of UInt32 and one step past each.
      both_forms = CoverageSummary.from_json(%({"files": [{"file": "/r/src/a.cr", "covered_lines": 1, "total_lines": 2},
                                                          {"file": "/r/src/b.cr", "covered_lines": "3", "total_lines": "3"}]}))
      check.call("a count written as a number is read", both_forms.list_of_files[0].covered_lines == 1_u32)
      check.call("a count written as a string is read", both_forms.list_of_files[1].covered_lines == 3_u32)
      check.call("the total is computed from the files", both_forms.covered_lines == 4 && both_forms.total_lines == 5 && both_forms.percent_covered == 80.0)
      check.call("the lowest-covered file comes first", both_forms.list_of_lowest_files(1_u8).first.file == "/r/src/a.cr")
      largest = UInt32::MAX
      edge_json = %({"files": [{"file": "x", "covered_lines": 0, "total_lines": #{largest}}]})
      check.call("a count of 0 and of UInt32::MAX is read", CoverageSummary.from_json(edge_json).total_lines == largest)
      string_edge_json = %({"files": [{"file": "x", "covered_lines": "0", "total_lines": "#{largest}"}]})
      check.call("a string count of 0 and of UInt32::MAX is read", CoverageSummary.from_json(string_edge_json).total_lines == largest)
      check.call("a count of -1 is refused", refuses.call("outside 0..", -> { CoverageSummary.from_json(%({"files": [{"file": "x", "covered_lines": -1, "total_lines": 1}]})); nil }))
      check.call("a count of UInt32::MAX + 1 is refused", refuses.call("outside 0..", -> { CoverageSummary.from_json(%({"files": [{"file": "x", "covered_lines": 0, "total_lines": #{largest.to_u64 + 1}}]})); nil }))
      check.call("a string count of UInt32::MAX + 1 is refused", refuses.call("not a whole number", -> { CoverageSummary.from_json(%({"files": [{"file": "x", "covered_lines": "0", "total_lines": "#{largest.to_u64 + 1}"}]})); nil }))
      check.call("a string count of -1 is refused", refuses.call("not a whole number", -> { CoverageSummary.from_json(%({"files": [{"file": "x", "covered_lines": "-1", "total_lines": "1"}]})); nil }))
      check.call("more covered lines than lines is refused", refuses.call("2 covered lines of 1", -> { CoverageSummary.from_json(%({"files": [{"file": "x", "covered_lines": 2, "total_lines": 1}]})); nil }))
      check.call("covered lines equal to lines are read", CoverageSummary.from_json(%({"files": [{"file": "x", "covered_lines": 1, "total_lines": 1}]})).percent_covered == 100.0)
      check.call("an empty file counts as covered", CoveredFile.new("x", 0_u32, 0_u32).percent_covered == 100.0)

      # Scopes.
      check.call("--within keeps only the files under the prefix", both_forms.select_files("/r/src/b", nil).list_of_files.map(&.file) == ["/r/src/b.cr"])
      check.call("--outside drops the files under the prefix", both_forms.select_files(nil, "/r/src/b").list_of_files.map(&.file) == ["/r/src/a.cr"])

      # The command line.
      check.call("an unknown option is refused", refuses.call("unknown option --withn", -> { Arguments.parse(["c.json", "--withn", "src/"]); nil }))
      check.call("an empty prefix is refused", refuses.call("non-empty path prefix", -> { Arguments.parse(["c.json", "--within", ""]); nil }))
      check.call("a missing prefix is refused", refuses.call("non-empty path prefix", -> { Arguments.parse(["c.json", "--outside"]); nil }))
      check.call("no coverage file is refused", refuses.call("usage:", -> { Arguments.parse([] of String); nil }))
      check.call("a third positional argument is refused", refuses.call("usage:", -> { Arguments.parse(["c.json", "f", "extra"]); nil }))
      check.call("two positional arguments and both scopes are read", Arguments.parse(["c.json", "f", "--within", "src/a/", "--outside", "src/a/b/"]).scope == "src/a/ outside src/a/b/")

      # Exit statuses of a whole run.
      Dir.mkdir_p(scratch = File.join(Dir.tempdir, "coverage_report_self_test_#{Process.pid}"))
      begin
        coverage_path = File.join(scratch, "coverage.json")
        floor_path = File.join(scratch, "floor")
        File.write(coverage_path, %({"files": [{"file": "#{Dir.current}/src/x.cr", "covered_lines": "543", "total_lines": "1000"}]}))
        quiet = IO::Memory.new
        # Runs the report and tells whether it exited with *status* and wrote
        # *reason* to its error output.
        exits_with = ->(arguments : Array(String), status : Int32, reason : String) do
          captured_errors = IO::Memory.new
          CoverageReport.run(arguments, quiet, captured_errors, nil) == status && captured_errors.to_s.includes?(reason)
        end
        File.write(floor_path, "54.3\n")
        check.call("a run at the floor exits 0", CoverageReport.run([coverage_path, floor_path], quiet, quiet, nil) == EXIT_AT_OR_ABOVE)
        File.write(floor_path, "54.4\n")
        check.call("a run one tenth below the floor exits 1", exits_with.call([coverage_path, floor_path], EXIT_BELOW_FLOOR, "is below the floor of 54.4%"))
        File.write(floor_path, "54.30\n")
        check.call("a run with a malformed floor exits 2", exits_with.call([coverage_path, floor_path], EXIT_UNUSABLE_INPUT, "coverage_report: the floor must be"))
        check.call("a run with a missing floor file exits 2", exits_with.call([coverage_path, File.join(scratch, "absent")], EXIT_UNUSABLE_INPUT, File.join(scratch, "absent")))
        check.call("a run whose scope holds no file exits 2", exits_with.call([coverage_path, "--within", "src/none/"], EXIT_UNUSABLE_INPUT, "lists no files in"))
        File.write(coverage_path, %({"files": [{"file": "x", "covered_lines": 2, "total_lines": 1}]}))
        check.call("a run with impossible counts exits 2", exits_with.call([coverage_path], EXIT_UNUSABLE_INPUT, "2 covered lines of 1"))
        summary_file = File.join(scratch, "summary.md")
        File.write(coverage_path, %({"files": [{"file": "#{Dir.current}/src/x.cr", "covered_lines": "543", "total_lines": "1000"}]}))
        CoverageReport.run([coverage_path], quiet, quiet, summary_file)
        check.call("a run appends its report to the summary path it is given", File.read(summary_file).includes?("543 of 1000 lines"))
        check.call("an empty summary path is ignored", CoverageReport.run([coverage_path], quiet, quiet, "") == EXIT_AT_OR_ABOVE)
        File.write(coverage_path, "{")
        check.call("a run with broken JSON exits 2", exits_with.call([coverage_path], EXIT_UNUSABLE_INPUT, "coverage_report: Unexpected token"))
      ensure
        FileUtils.rm_rf(scratch)
      end

      list_of_failures.each { |description| errors.puts "self-test failed: #{description}" }
      output.puts "coverage_report self-test: #{list_of_failures.empty? ? "all checks passed" : "#{list_of_failures.size} failed"}"
      list_of_failures.empty? ? EXIT_AT_OR_ABOVE : EXIT_BELOW_FLOOR
    end
  end
end

exit CoverageReport.run(ARGV)
