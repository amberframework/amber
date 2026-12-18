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
# Exit status: 0 at or above the floor, 1 below it, 2 for unreadable input.
# On GitHub Actions the report is also added to the job summary.
require "json"

module CoverageReport
  FLOOR_FORMAT        = /\A(?:100\.0|[1-9]?[0-9]\.[0-9])\n?\z/
  LOWEST_FILES_SHOWN  = 10_u8
  EXIT_BELOW_FLOOR    =     1
  EXIT_UNUSABLE_INPUT =     2

  class InputError < Exception
  end

  # kcov writes line counts as numbers at the top level and as strings in
  # each file's entry; both become a UInt32.
  module LineCountConverter
    def self.from_json(pull : JSON::PullParser) : UInt32
      if pull.kind.int?
        pull.read_int.to_u32
      else
        pull.read_string.to_u32
      end
    end
  end

  struct CoveredFile
    include JSON::Serializable

    getter file : String = ""
    @[JSON::Field(converter: CoverageReport::LineCountConverter)]
    getter covered_lines : UInt32 = 0_u32
    @[JSON::Field(converter: CoverageReport::LineCountConverter)]
    getter total_lines : UInt32 = 0_u32

    def initialize(@file : String, @covered_lines : UInt32, @total_lines : UInt32)
    end

    def uncovered_lines : UInt32
      total_lines - covered_lines
    end

    def percent_covered : Float64
      return 100.0 if total_lines.zero?
      covered_lines * 100.0 / total_lines
    end
  end

  struct CoverageSummary
    include JSON::Serializable

    @[JSON::Field(key: "files")]
    getter list_of_files : Array(CoveredFile) = [] of CoveredFile

    def initialize(@list_of_files : Array(CoveredFile))
    end

    # Computed from the files rather than read from kcov's rounded total, so
    # the comparison with the floor keeps full precision.
    def covered_lines : UInt64
      list_of_files.sum(0_u64, &.covered_lines.to_u64)
    end

    def total_lines : UInt64
      list_of_files.sum(0_u64, &.total_lines.to_u64)
    end

    def percent_covered : Float64
      return 0.0 if total_lines.zero?
      covered_lines * 100.0 / total_lines
    end

    def select_files(within : String?, outside : String?) : CoverageSummary
      selected = list_of_files.select do |covered_file|
        path = CoverageReport.relative_path(covered_file.file)
        (within.nil? || path.starts_with?(within)) && (outside.nil? || !path.starts_with?(outside))
      end
      CoverageSummary.new(selected)
    end

    def list_of_lowest_files(limit : UInt8) : Array(CoveredFile)
      list_of_files.sort_by { |covered_file| {covered_file.percent_covered, -covered_file.uncovered_lines.to_i64} }.first(limit)
    end
  end

  def self.read_floor(text : String) : Float64
    raise InputError.new("the floor must be a percentage with one decimal place, such as 54.3 (found #{text.inspect})") unless text.matches?(FLOOR_FORMAT)
    text.strip.to_f64
  end

  # Tenths are counted with a small allowance, so that 54.3 stored as a binary
  # fraction (54.29999...) still counts as 543 tenths.
  TENTH_ALLOWANCE = 1e-9

  # A floor of 54.3 holds while the coverage is 54.3 or higher; the floor
  # carries one decimal place, so the comparison is done in tenths.
  def self.meets_floor?(percent_covered : Float64, floor : Float64) : Bool
    (percent_covered * 10 + TENTH_ALLOWANCE).floor >= (floor * 10).round
  end

  # The floor a measurement supports: its percentage cut down to one decimal.
  def self.floor_for(percent_covered : Float64) : Float64
    (percent_covered * 10 + TENTH_ALLOWANCE).floor / 10
  end

  def self.relative_path(path : String) : String
    root = Dir.current + "/"
    path.starts_with?(root) ? path[root.size..] : path
  end

  def self.report(summary : CoverageSummary, scope : String, floor : Float64?, floor_path : String?) : String
    String.build do |report|
      report << "## Line coverage of " << scope << "\n\n"
      report << "**" << summary.percent_covered.round(2) << "%** (" << summary.covered_lines << " of " << summary.total_lines << " lines)"
      if floor && floor_path
        report << ", floor " << floor << "% in `" << floor_path << "`"
      end
      report << "\n\n| Lowest-covered file | Lines covered | Coverage |\n|---|---|---|\n"
      summary.list_of_lowest_files(LOWEST_FILES_SHOWN).each do |covered_file|
        report << "| `" << relative_path(covered_file.file) << "` | " << covered_file.covered_lines << " of " << covered_file.total_lines << " | " << covered_file.percent_covered.round(1) << "% |\n"
      end
    end
  end

  def self.run(arguments : Array(String)) : Int32
    return SelfTest.run if arguments == ["--self-test"]
    within = nil.as(String?)
    outside = nil.as(String?)
    list_of_positional_arguments = [] of String
    remaining = arguments.each
    while (argument = remaining.next).is_a?(String)
      if argument == "--within" || argument == "--outside"
        prefix = remaining.next
        raise InputError.new("#{argument} needs a path prefix") unless prefix.is_a?(String)
        argument == "--within" ? (within = prefix) : (outside = prefix)
      else
        list_of_positional_arguments << argument
      end
    end
    coverage_path = list_of_positional_arguments[0]? || raise InputError.new("usage: coverage_report.cr COVERAGE_JSON [FLOOR_FILE] [--within PREFIX] [--outside PREFIX]")
    summary = CoverageSummary.from_json(File.read(coverage_path)).select_files(within, outside)
    scope = within || "src/"
    scope += " outside #{outside}" if outside
    raise InputError.new("#{coverage_path} lists no files in #{scope}: kcov saw none of its lines") if summary.list_of_files.empty?
    floor_path = list_of_positional_arguments[1]?
    floor = floor_path ? read_floor(File.read(floor_path)) : nil

    text = report(summary, scope, floor, floor_path)
    STDOUT.puts text
    if summary_path = ENV["GITHUB_STEP_SUMMARY"]?
      File.write(summary_path, text, mode: "a")
    end
    return 0 unless floor

    if meets_floor?(summary.percent_covered, floor)
      supported_floor = floor_for(summary.percent_covered)
      if supported_floor > floor
        STDOUT.puts "Coverage is above the floor: raise #{floor_path} to #{supported_floor} in this pull request to keep the gain."
      end
      0
    else
      STDERR.puts "Line coverage #{summary.percent_covered.round(2)}% is below the floor of #{floor}% in #{floor_path}. Add specs for the lines this change left uncovered."
      EXIT_BELOW_FLOOR
    end
  rescue error : InputError | JSON::ParseException | File::Error | ArgumentError
    STDERR.puts "coverage_report: #{error.message}"
    EXIT_UNUSABLE_INPUT
  end

  # Boundary checks of the floor rule, run in CI before the report.
  module SelfTest
    def self.run : Int32
      list_of_failures = [] of String
      check = ->(description : String, passed : Bool) { list_of_failures << description unless passed }

      check.call("a coverage equal to the floor meets it", CoverageReport.meets_floor?(54.3, 54.3))
      check.call("a coverage just above the floor meets it", CoverageReport.meets_floor?(54.39, 54.3))
      check.call("a coverage one hundredth below the floor misses it", !CoverageReport.meets_floor?(54.29, 54.3))
      check.call("a floor of 0.0 is met by no coverage at all", CoverageReport.meets_floor?(0.0, 0.0))
      check.call("a floor of 100.0 is met by full coverage", CoverageReport.meets_floor?(100.0, 100.0))
      check.call("the supported floor cuts down, never up", CoverageReport.floor_for(54.38) == 54.3)
      check.call("the smallest floor 0.0 is read", CoverageReport.read_floor("0.0\n") == 0.0)
      check.call("the largest floor 100.0 is read", CoverageReport.read_floor("100.0") == 100.0)
      ["100.1", "54", "54.30", "-1.0", "", "abc"].each do |text|
        refused = begin
          CoverageReport.read_floor(text)
          false
        rescue InputError
          true
        end
        check.call("the floor #{text.inspect} is refused", refused)
      end

      kcov_json = %({"files": [{"file": "/r/src/a.cr", "percent_covered": "50.00", "covered_lines": "1", "total_lines": "2"},
                               {"file": "/r/src/b.cr", "percent_covered": "100.00", "covered_lines": "3", "total_lines": "3"}],
                     "percent_covered": "80.00", "covered_lines": 4, "total_lines": 5})
      summary = CoverageSummary.from_json(kcov_json)
      check.call("kcov's string and number counts are both read", summary.covered_lines == 4 && summary.total_lines == 5)
      check.call("the total is computed from the files", summary.percent_covered == 80.0)
      check.call("the lowest-covered file comes first", summary.list_of_lowest_files(1_u8).first.file == "/r/src/a.cr")
      inside_lsp = summary.select_files("/r/src/b", nil)
      check.call("--within keeps only the files under the prefix", inside_lsp.list_of_files.map(&.file) == ["/r/src/b.cr"])
      outside_lsp = summary.select_files(nil, "/r/src/b")
      check.call("--outside drops the files under the prefix", outside_lsp.list_of_files.map(&.file) == ["/r/src/a.cr"])
      check.call("an empty file counts as covered", CoveredFile.new("x", 0_u32, 0_u32).percent_covered == 100.0)

      list_of_failures.each { |description| STDERR.puts "self-test failed: #{description}" }
      STDOUT.puts "coverage_report self-test: #{list_of_failures.empty? ? "all checks passed" : "#{list_of_failures.size} failed"}"
      list_of_failures.empty? ? 0 : EXIT_BELOW_FLOOR
    end
  end
end

exit CoverageReport.run(ARGV)
