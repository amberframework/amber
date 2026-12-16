# frozen_string_literal: true

# Proves that the pull-request floor build (decision 0062: `crystal build
# --no-codegen` of the build entry on Crystal 1.20.0) type-checks every piece
# of code that compiles only below Crystal 1.22.
#
# It finds that code from the macro conditions in src/: the body of
# `{% if compare_versions(Crystal::VERSION, "1.22.x") < 0 %}` and the
# `{% elsif %}` / `{% else %}` branches of `... >= 0 %}`, leaving out code an
# enclosing 1.22-or-later branch hides from Crystal 1.20. In each `def` there
# it plants a call to an undefined method as the body's first line; a region
# with no `def` gets the call on its first line. For each plant, alone, in a
# copy of the tree, it runs the floor build and expects the compiler to name
# the planted call. A build that passes means the entry never reaches that
# code, so a mistake there would merge green (#2190).
#
#   ruby scripts/check_floor_build_reach.rb --list
#   ruby scripts/check_floor_build_reach.rb --compiler /path/to/crystal-1.20.0/bin/crystal
#
# Exits 0 when every plant fails the build, 1 when a plant is not reached or
# the clean tree does not build, and 2 on a usage error.
require "fileutils"
require "open3"
require "tmpdir"

module FloorBuildReach
  ROOT = File.expand_path("..", __dir__)
  ENTRY = "scripts/linkage/minimal_json_app.cr"
  PROBE_PREFIX = "amber_floor_probe_"

  # A macro tag that is not escaped (`\{%` belongs to a macro's output).
  MACRO_TAG = /(?<!\\)\{%-?\s*(if|unless|elsif|else|end|for|begin)\b(.*?)-?%\}/.freeze
  VERSION_CONDITION = /\Acompare_versions\(Crystal::VERSION, "1\.22\.\d+"\) (<|>=) 0\z/.freeze
  DEF_LINE = /\A\s*(?:(?:private|protected)\s+)?def\s/.freeze

  # One place to plant an undefined call: the line it goes before, and what
  # the plant stands for in the report.
  Target = Struct.new(:path, :line_number, :description)

  # One open macro tag and the branch it is in. A branch is `:below` when it
  # compiles only below 1.22, `:above` when only on 1.22 and later, and
  # `:any` when the 1.22 condition does not decide it.
  Frame = Struct.new(:operator, :branch, :id)

  def self.branch_for(operator, first_branch)
    return :any unless operator

    below_first = operator == "<"
    first_branch == below_first ? :below : :above
  end

  # The 0-based indexes of the lines in *lines* that compile only below
  # 1.22, each with the id of the tag branch that put it there. Lines that
  # hold a macro tag are not code lines.
  def self.below_lines(lines)
    stack = []
    next_id = 0
    marks = {}
    lines.each_with_index do |line, index|
      tags = line.scan(MACRO_TAG)
      if tags.empty? && !line.strip.empty?
        below = stack.reverse.find { |frame| frame.branch == :below }
        hidden = stack.any? { |frame| frame.branch == :above }
        marks[index] = below.id if below && !hidden
      end
      tags.each do |keyword, rest|
        case keyword
        when "if", "unless", "for", "begin"
          version = keyword == "if" ? VERSION_CONDITION.match(rest.strip) : nil
          operator = version && version[1]
          next_id += 1
          stack.push(Frame.new(operator, branch_for(operator, true), next_id))
        when "elsif", "else"
          frame = stack.last
          raise ArgumentError, "line #{index + 1}: {% #{keyword} %} with no open tag" unless frame

          next_id += 1
          frame.branch = branch_for(frame.operator, false)
          frame.id = next_id
        when "end"
          raise ArgumentError, "line #{index + 1}: {% end %} with no open tag" unless stack.pop
        end
      end
    end
    raise ArgumentError, "#{stack.size} macro tag(s) never closed" unless stack.empty?

    marks
  end

  # The 0-based index of the first body line of the `def` at *index*, whose
  # signature may run over several lines until its parentheses close.
  def self.body_start(lines, index)
    depth = 0
    index.upto(lines.size - 1) do |current|
      depth += lines[current].count("(") - lines[current].count(")")
      return current + 1 if depth <= 0
    end
    raise ArgumentError, "line #{index + 1}: the def's parentheses never close"
  end

  # Every plant for one file's text, in line order: the first body line of
  # each `def` below 1.22, and the first line of each region with no `def`.
  def self.targets_in(path, text)
    lines = text.lines
    marks = below_lines(lines)
    targets = []
    regions_with_a_def = {}
    marks.each do |index, region|
      next unless DEF_LINE.match?(lines[index])

      regions_with_a_def[region] = true
      targets << Target.new(path, body_start(lines, index) + 1, lines[index].strip)
    end
    first_line_of_region = {}
    marks.each { |index, region| first_line_of_region[region] ||= index }
    first_line_of_region.each do |region, index|
      next if regions_with_a_def[region]

      targets << Target.new(path, index + 1, "code: #{lines[index].strip}")
    end
    targets.sort_by(&:line_number)
  end

  def self.targets(root = ROOT)
    Dir.glob("src/**/*.cr", base: root).sort.flat_map do |path|
      text = File.read(File.join(root, path))
      next [] unless text.include?("compare_versions(Crystal::VERSION, \"1.22.")

      targets_in(path, text)
    end
  end

  # *text* with the call `amber_floor_probe_<id>` on its own line before
  # *line_number*, indented like that line.
  def self.planted(text, line_number, id)
    lines = text.lines
    indent = lines.fetch(line_number - 1)[/\A[ \t]*/]
    lines.insert(line_number - 1, "#{indent}#{PROBE_PREFIX}#{id}\n")
    lines.join
  end

  def self.build(compiler, tree, cache)
    Open3.capture2e({"CRYSTAL_CACHE_DIR" => cache}, compiler, "build", "--no-codegen", ENTRY, chdir: tree)
  end

  def self.run(compiler, out = $stdout)
    list_of_targets = targets
    Dir.mktmpdir("floor-build-reach") do |scratch|
      tree = File.join(scratch, "tree")
      FileUtils.mkdir_p(File.join(tree, "scripts"))
      %w[src lib shard.yml shard.lock].each { |tree_entry| FileUtils.cp_r(File.join(ROOT, tree_entry), tree) }
      FileUtils.cp_r(File.join(ROOT, File.dirname(ENTRY)), File.join(tree, "scripts"))
      cache = File.join(scratch, "cache")
      output, status = build(compiler, tree, cache)
      unless status.success?
        out.puts "the clean tree does not build:", output.lines.last(5)
        return 1
      end
      missed = 0
      list_of_targets.each_with_index do |target, id|
        file = File.join(tree, target.path)
        original = File.read(file)
        File.write(file, planted(original, target.line_number, id))
        output, status = build(compiler, tree, cache)
        File.write(file, original)
        place = "#{target.path}:#{target.line_number} #{target.description}"
        if output.include?("#{PROBE_PREFIX}#{id}")
          out.puts "reached #{place}"
        else
          missed += 1
          reason = status.success? ? "the build passed" : "another error: #{output.lines.last.to_s.strip}"
          out.puts "MISSED  #{place} (#{reason})"
        end
      end
      out.puts "#{list_of_targets.size} plants, #{list_of_targets.size - missed} reached, #{missed} missed"
      missed.zero? ? 0 : 1
    end
  end
end

if $PROGRAM_NAME == __FILE__
  if ARGV == ["--list"]
    FloorBuildReach.targets.each { |target| puts "#{target.path}:#{target.line_number} #{target.description}" }
  elsif ARGV.size == 2 && ARGV.first == "--compiler"
    exit FloorBuildReach.run(ARGV.last)
  else
    warn "usage: check_floor_build_reach.rb --list | --compiler PATH_TO_CRYSTAL_1_20"
    exit 2
  end
end
