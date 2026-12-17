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
#   ruby scripts/check_floor_build_reach.rb --compiler /path/to/crystal-1.20.0/bin/crystal [--entry FILE]
#
# `--entry` builds another file than the floor build's entry, to see what
# that file would leave unchecked (`--entry src/amber.cr` misses some). The
# floor-build job in .github/workflows/ci.yml runs it with the default entry.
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
  # Any 1.22 version check, however it is written: the exact form above is
  # read, every other one is refused.
  ANY_VERSION_CHECK = /compare_versions\s*\(.*"1\.22\./.freeze
  # A condition that reads the compiler's version. One written without
  # `compare_versions` (`Crystal::VERSION.starts_with?("1.21")`) is refused.
  VERSION_READ = /Crystal::VERSION/.freeze
  DEF_LINE = /\A\s*(?:(?:private|protected)\s+)?def\s/.freeze
  # A line that starts like a constant definition: any Crystal constant name
  # (an uppercase letter, then word characters), maybe namespaced and
  # `private`, at the start or after a `;`, then `=`. It marks a tag line
  # (`MAP = {% if ... %}`) as code; `definition_on` decides what is planted.
  CONSTANT_LINE = /\A(?:.*;)?\s*(?:private\s+)?[A-Z]\w*(?:::[A-Z]\w*)*\s*=(?![=~>])/.freeze
  # Any assignment to a capitalized or namespaced name on a line.
  CAPITALIZED_ASSIGNMENT = /([A-Z]\w*(?:::[A-Z]\w*)*)\s*=(?![=~>])/.freeze
  # What may come before the one definition the check reads.
  DEFINITION_START = /(?:\A|;)\s*(?:private\s+)?\z/.freeze
  # A type defined on one line below 1.22: `record Name`, `alias Name = ...`
  # or `enum Name`, maybe `private` and namespaced. Its plant renames it.
  TYPE_LINE = /\A\s*(?:private\s+)?(record|alias|enum)\s+([A-Z]\w*(?:::[A-Z]\w*)*)/.freeze
  # A `class` or `struct` line, maybe `private` or `abstract`. In a region
  # with no `def`, constant or other type, its plant renames it.
  CLASS_LINE = /\A\s*(?:private\s+)?(?:abstract\s+)?(class|struct)\s+([A-Z]\w*(?:::[A-Z]\w*)*)/.freeze
  # A macro tag that tests a condition, opening a statement that may run
  # over several lines.
  CONDITION_TAG = /\{%-?\s*(?:if|unless|elsif)\b/.freeze
  # Characters after which a `/` starts a regex literal rather than a
  # division: nothing, an operator, an opening bracket or a separator.
  # A `!` or `?` ends a method name when it follows a word character
  # (`not_nil! / 2`, `valid? / 2`), so there it is no operator.
  REGEX_START_AFTER = /(?:\A|[=(\[{,;|&~:+*%<>-]|(?<!\w)[!?]|\b(?:when|return|if|elsif|unless|then|while|until|and|or|not))\s*\z/.freeze
  # The message for a line that a `/` shares with a second statement.
  SLASH_AND_SECOND_STATEMENT = "a `/` and a `;` share this line; put each statement on its own line"
  # Any line that defines a type or namespace, for the index of where each
  # name is defined (`definitions_in`): its indentation, keyword and name.
  ANY_DEFINITION_LINE = /\A([ \t]*)(?:private\s+)?(?:abstract\s+)?(class|struct|module|enum|lib|record|alias|annotation)\s+([A-Z]\w*(?:::[A-Z]\w*)*)/.freeze
  # The keywords of `ANY_DEFINITION_LINE` whose following, deeper indented
  # lines are defined inside the type they name.
  NAMESPACE_KEYWORDS = %w[class struct module enum lib].freeze
  # A percent literal (`%(...)`, `%w[...]`, `%r{...}`) where a value can
  # start, that is, not right after a name, a `)` or a `]`, where `%` is the
  # remainder operator. The line scanners cannot read inside one.
  PERCENT_LITERAL = /(?<![\w)\]])%[qQwWirx]?[(\[{<|]/.freeze
  # A quote or a nested brace inside an interpolation (`"#{'"'}"`,
  # `"#{h["a"]}"`, `"#{ {1 => 2}[1] }"`): a quote there ends no string, and
  # a brace hides where the interpolation ends, so the line scanners would
  # read the rest of the line wrongly. A `/` or a backtick there
  # (`"#{foo /ab}"`, `"#{`ls}"`) may open a regex or a command the
  # scanners never see, whose text runs onto the next lines (#2269).
  QUOTE_IN_INTERPOLATION = /#\{[^}]*["'{\/`]/.freeze
  # The start of a heredoc (`<<-TEXT`, `<<-'TEXT'`), whose text runs on
  # the lines after it.
  HEREDOC_START = /<<-['"]?[A-Za-z_]/.freeze
  # The message for a string, regex or command that runs past the end of
  # the line it opens on.
  STRING_PAST_ITS_LINE = "close this string, regex or command on the line that opens it, joining one-line strings with `+`; " \
                         "the line scanners read each line alone, so text a string, regex, command or heredoc carries onto " \
                         "later lines (`def x`, `{{`) would be read as code"
  # A name and then spaces at the end of the code before a `/`: there the
  # compiler reads `/` as a division when the name is a variable and as the
  # start of a regex when it is a call (`foo /ab/`), which the text cannot
  # tell (#2269).
  NAME_AND_SPACE_BEFORE = /(?<![\w@$])[A-Za-z_]\w*[?!]?[ \t]+\z/.freeze
  # The message for such a `/` with no space after it.
  SLASH_AFTER_A_NAME = "after a name and a space, a `/` with no space after it starts a regex when the name is a call; " \
                       "write a division with a space after the `/` (`size / 2`) and a regex argument in parentheses " \
                       "(`foo(/ab/)`)"
  # An `alias` definition, maybe `private`, at the start of a line's code
  # or after a `;`: the alias name.
  ALIAS_DEFINITION = /(?:\A|;)\s*(?:private\s+)?alias\s+([A-Z]\w*(?:::[A-Z]\w*)*)\s*=/.freeze
  # A `macro` line, maybe `private`, and the macro's name.
  MACRO_NAME_LINE = /\A(\s*)(?:private\s+)?macro\s+(\w+[?!]?)/.freeze
  # A line of `--error-trace` output that names where a frame is.
  TRACE_FRAME = /^In (.+):(\d+):\d+\s*$/.freeze
  # A `macro` definition, maybe `private`.
  MACRO_LINE = /\A\s*(?:private\s+)?macro\s/.freeze
  # A `def` line, maybe `private`, `protected` or `abstract`. A type
  # plant leaves such a line and its body as written: Crystal checks a
  # method only when something calls it, so a use there shows reach.
  ANY_DEF_LINE = /\A\s*(?:(?:private|protected|abstract)\s+)*def\s/.freeze

  # One plant: the line it goes before (a call) or renames (a constant),
  # what it stands for in the report, and, for the `{% elsif %}` and
  # `{% else %}` branches of one `>= 0` tag, the tag they share (only one of
  # them compiles on a given Crystal, so one reached plant covers the group).
  # *constant* is the defined name for a constant plant (`MAP`,
  # `HTTP::MAP`), nil for a call.
  # *type_keyword* is `record`, `alias`, `enum`, `class` or `struct` when
  # *constant* names a type that keyword defines, nil otherwise.
  # *region_lines* is the range of code lines of a type target's region.
  # Its plant renames the type's uses there outside `def` lines and bodies
  # as well as its definition (`getter parent : Store?`, a sibling's
  # `getter store : Store?`), so only a use from outside the region, or in
  # a method that something calls, can fail the build.
  # Each type plant is reached only by a use of its own type from outside
  # the region: a sibling used from outside that names the type only in a
  # declaration (`getter store : Store?`) does not reach the type's methods.
  # *macro_block* is the range of lines of the outermost macro tag around a
  # type target's region, from the tag to its `{% end %}`: a build error
  # whose trace starts there started in code the plant does not stand for.
  Target = Struct.new(:path, :line_number, :description, :alternative_group, :constant, :type_keyword,
                      :region_lines, :macro_block)

  # One open macro tag and the branch it is in. A branch is `:below` when it
  # compiles only below 1.22, `:above` when only on 1.22 and later, and
  # `:any` when the 1.22 condition does not decide it. *tag_id* names the
  # tag; *id* names its current branch.
  Frame = Struct.new(:operator, :branch, :id, :tag_id, :has_alternatives)

  # Where a below-1.22 code line sits: its branch, the tag whose
  # alternative branches it belongs to, if any, and the 0-based index of the
  # line holding the outermost macro tag around it.
  Mark = Struct.new(:region, :alternative_group, :outer_tag_index)

  def self.branch_for(operator, first_branch)
    return :any unless operator

    below_first = operator == "<"
    first_branch == below_first ? :below : :above
  end

  # The 0-based indexes of the lines in *lines* that compile only below
  # 1.22, each with its `Mark`. Lines that hold a macro tag, and the lines of
  # a `{% ... %}` statement spread over several lines, are not code lines,
  # except a constant definition before an expression tag
  # (`MAP = {% if ... %}`), which is marked for its constant plant.
  def self.below_lines(lines)
    stack = []
    next_id = 0
    marks = {}
    tag_start = {}
    in_macro_statement = false
    lines.each_with_index do |line, index|
      if in_macro_statement
        in_macro_statement = !line.include?("%}")
        next
      end
      unescaped = line.gsub("\\{%", "")
      if unescaped.include?("{%") && !unescaped.include?("%}")
        refuse_split_version_tag(lines, index)
        in_macro_statement = true
        next
      end
      tags = line.scan(MACRO_TAG)
      version_tag_line = version_tag_on_line?(tags, stack)
      code_line = tags.empty? || CONSTANT_LINE.match?(line[0, line.index(MACRO_TAG)]) ||
                  (!version_tag_line && !line.gsub(MACRO_TAG, "").strip.empty?)
      if code_line && !line.strip.empty?
        below = stack.reverse.find { |frame| frame.branch == :below }
        hidden = stack.any? { |frame| frame.branch == :above }
        if below && !hidden
          marks[index] = Mark.new(below.id, below.has_alternatives ? below.tag_id : nil, tag_start[stack.first.tag_id])
        end
      end
      refuse_body_on_a_version_tag_line(line, tags, index) if version_tag_line
      tags.each do |keyword, rest|
        case keyword
        when "if", "unless", "for", "begin"
          refuse_unread_version_condition(keyword, rest, index)
          version = keyword == "if" ? VERSION_CONDITION.match(rest.strip) : nil
          operator = version && version[1]
          next_id += 1
          tag_start[next_id] = index
          stack.push(Frame.new(operator, branch_for(operator, true), next_id, next_id, false))
        when "elsif", "else"
          refuse_unread_version_condition(keyword, rest, index)
          frame = stack.last
          raise ArgumentError, "line #{index + 1}: {% #{keyword} %} with no open tag" unless frame

          next_id += 1
          frame.branch = branch_for(frame.operator, false)
          frame.id = next_id
          frame.has_alternatives ||= keyword == "elsif" && frame.branch == :below
        when "end"
          raise ArgumentError, "line #{index + 1}: {% end %} with no open tag" unless stack.pop
        end
      end
    end
    raise ArgumentError, "#{stack.size} macro tag(s) never closed" unless stack.empty?

    marks
  end

  # A `{% ... %}` statement that starts on line *index* and runs over
  # several lines is skipped, so a version check split over its lines would
  # leave its branch unread and its `{% end %}` unmatched; it is refused.
  # A statement that only reads `Crystal::VERSION` without testing it, such
  # as a `raise` naming the version, is skipped like any other.
  def self.refuse_split_version_tag(lines, index)
    last = (index...lines.size).find { |current| current > index && lines[current].include?("%}") } || (lines.size - 1)
    statement = lines[index..last].join
    version_condition = CONDITION_TAG.match?(statement) && VERSION_READ.match?(statement)
    return unless ANY_VERSION_CHECK.match?(statement) || version_condition

    raise ArgumentError, "line #{index + 1}: write a 1.22 check on one line, as " \
                         "{% if compare_versions(Crystal::VERSION, \"1.22.N\") < 0 %} or >= 0; " \
                         "got a tag that runs to line #{last + 1}"
  end

  # A 1.22 version check the region finder cannot read (`unless`, `elsif`,
  # `<=`, `>`, or one joined with `&&`) would leave its code without a
  # plant, so it is refused rather than passed over.
  # Reversed arguments and a check written without its spaces are refused
  # the same way.
  # A condition that reads `Crystal::VERSION` without `compare_versions`
  # is refused with the same message.
  def self.refuse_unread_version_condition(keyword, condition, index)
    unread_version_read = VERSION_READ.match?(condition) && !condition.include?("compare_versions")
    return unless ANY_VERSION_CHECK.match?(condition) || unread_version_read
    return if keyword == "if" && VERSION_CONDITION.match?(condition.strip)

    raise ArgumentError, "line #{index + 1}: write a 1.22 check as {% if compare_versions(Crystal::VERSION, \"1.22.N\") < 0 %} " \
                         "or >= 0, alone in its tag; got {% #{keyword}#{condition.rstrip} %}"
  end

  # Whether one of *tags* opens a 1.22 tag or is the `elsif`, `else` or
  # `end` of one, following the tags in their order on the line.
  def self.version_tag_on_line?(tags, stack)
    operators = stack.map(&:operator)
    tags.any? do |keyword, rest|
      case keyword
      when "if", "unless", "for", "begin"
        version = keyword == "if" && VERSION_CONDITION.match?(rest.strip)
        operators.push(version ? "1.22" : nil)
        version
      when "elsif", "else"
        !operators.last.nil?
      when "end"
        !operators.pop.nil?
      end
    end
  end

  # A branch body that shares a line with one of a 1.22 tag's tags would be
  # no code line and get no plant, so it is refused. Code before an opening
  # tag is the expression the tag gives a value to (`processor = {% if %}`)
  # and stays.
  def self.refuse_body_on_a_version_tag_line(line, tags, index)
    first_tag_at = line.index(MACRO_TAG)
    opening_first = tags.first[0] == "if" && VERSION_CONDITION.match?(tags.first[1].strip)
    before = opening_first ? "" : line[0, first_tag_at].strip
    after = line[first_tag_at..-1].gsub(MACRO_TAG, "").strip
    return if before.empty? && after.empty?

    raise ArgumentError, "line #{index + 1}: put the body of a 1.22 branch on its own lines; got #{line.strip}"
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

  # The one constant defined on *line*, a code line below 1.22: `NAME = ...`
  # or `Ns::NAME = ...`, maybe `private`, at the start of the line or after
  # a `;`. Nil when the line assigns no capitalized name. Anything else the
  # plant could not cover is refused: two definitions on one line, a
  # definition elsewhere in the line, or a module or class on the line
  # whose own name is the constant's. An assignment after a `:` or `|` is a
  # parameter's default after its type and is not a definition.
  def self.definition_on(line, index)
    found = []
    code = code_only(line)
    code.scan(CAPITALIZED_ASSIGNMENT) do
      assignment = Regexp.last_match
      before = assignment.pre_match
      next if before.match?(/[\w:]\z/) || %w[: |].include?(before.rstrip[-1])

      found << [assignment[1], before]
    end
    return nil if found.empty?

    got = "got #{line.strip}"
    raise ArgumentError, "line #{index + 1}: write one constant definition per line; #{got}" if found.size > 1

    name, before = found.first
    unless DEFINITION_START.match?(before)
      raise ArgumentError, "line #{index + 1}: write a constant definition at the start of its line or after `;`, " \
                           "as NAME = value or Ns::NAME = value; #{got}"
    end
    last_segment = name.split("::").last
    if code.match?(/\b(?:module|class|struct|enum|lib)\s+(?:[A-Z]\w*::)*#{last_segment}\b/)
      raise ArgumentError, "line #{index + 1}: a module or class on this line has the constant's name #{last_segment}; " \
                           "define the constant on its own line; #{got}"
    end
    name
  end

  # Whether a `/` is a division or starts a regex cannot always be told
  # from the text (`line.matches? /"#/` against `size.not_nil! / 2`), and a
  # wrong guess can hide what follows it. So a code line below 1.22 whose
  # first `/` outside a string, char literal or comment is followed by a
  # `;` anywhere later on the line is refused.
  def self.refuse_slash_and_second_statement(line, index)
    position = 0
    while position < line.size
      character = line[position]
      break if character == "#"

      if character == "/"
        return unless line.index(";", position + 1)

        raise ArgumentError, "line #{index + 1}: #{SLASH_AND_SECOND_STATEMENT}; got #{line.strip}"
      elsif character == "'" && (char_literal = line[position..-1][/\A'(?:\\.[^']*|[^'\\])'/])
        position += char_literal.size
      elsif character == '"'
        closing = position + 1
        closing += (line[closing] == "\\" ? 2 : 1) while closing < line.size && line[closing] != '"'
        position = closing + 1
      else
        position += 1
      end
    end
  end

  # A percent literal or a quote inside an interpolation hides where a
  # string or comment starts from both line scanners (`code_only`,
  # `refuse_slash_and_second_statement`), so a code line below 1.22 holding
  # either is refused rather than read wrongly. The raw line is read, so a
  # string or comment holding `%(` or `#{'` is refused too.
  def self.refuse_unreadable_literal(line, index)
    if PERCENT_LITERAL.match?(line)
      raise ArgumentError, "line #{index + 1}: write this percent literal with quotes (\"...\", [\"a\", \"b\"]) " \
                           "or slashes (/.../); got #{line.strip}"
    end
    return unless QUOTE_IN_INTERPOLATION.match?(line)

    raise ArgumentError, "line #{index + 1}: assign the interpolated value to a local on its own line and interpolate the local; " \
                         "got #{line.strip}"
  end

  # A double-quoted string, a regex or a backtick command still open at the
  # end of a code line below 1.22, or a heredoc, carries text onto the lines after it that the line
  # scanners would read as code (`def x` taken for a `def`, hiding a `{{`
  # from `refuse_macro_built_names`), so the line that opens it is refused.
  def self.refuse_string_past_its_line(line, index)
    code, open_literal = code_and_open_literal(line)
    return unless open_literal || HEREDOC_START.match?(code)

    raise ArgumentError, "line #{index + 1}: #{STRING_PAST_ITS_LINE}; got #{line.strip}"
  end

  # A `/` after a name and a space with no space after it may start a regex
  # (`x = foo /ab`) whose text runs on unread, or may divide (`size /2`); the
  # text cannot tell which (`code_and_open_literal`), so a code line below
  # 1.22 holding one is refused (#2269).
  def self.refuse_slash_after_a_name(line, index)
    return unless code_and_open_literal(line)[2]

    raise ArgumentError, "line #{index + 1}: #{SLASH_AFTER_A_NAME}; got #{line.strip}"
  end

  # Where each type or namespace is defined in *texts* (path => text), by
  # its full path (`full_paths_in`): `{"HTTP::Server" => [["src/a.cr", 3], ...]}`.
  def self.definitions_in(texts)
    found = Hash.new { |hash, name| hash[name] = [] }
    texts.each do |path, text|
      full_paths_in(text.lines).each { |line_number, full_path| found[full_path] << [path, line_number] }
    end
    found
  end

  # The full path of the type or namespace each definition line of *lines*
  # defines, by 1-based line number: the written name inside the
  # namespaces whose definition lines enclose it by indentation, as
  # `crystal tool format` lays them out. A namespace closes at the `end`
  # indented like its definition line, or at the next definition line
  # indented as little or less. Crystal defines `class Config` in
  # `module Amber` as `Amber::Config`, and `class HTTP::Request` there as
  # `Amber::HTTP::Request`: the first segment of a written path is looked
  # up in the enclosing namespace only (#2270).
  def self.full_paths_in(lines)
    enclosing = []
    paths = {}
    lines.each_with_index do |line, index|
      closing = line.match(/\A([ \t]*)end\b/)
      enclosing.pop if closing && enclosing.any? && enclosing.last[0] == closing[1].size
      definition = ANY_DEFINITION_LINE.match(line)
      next unless definition

      indent = definition[1].size
      enclosing.pop while enclosing.any? && enclosing.last[0] >= indent
      paths[index + 1] = (enclosing.map(&:last) + [definition[3]]).join("::")
      one_line = code_only(line).match?(/\bend\s*\z/)
      enclosing.push([indent, definition[3]]) if NAMESPACE_KEYWORDS.include?(definition[2]) && !one_line
    end
    paths
  end

  # One name defined outside a type's region that may stand for the type
  # there (#2267). *kind* is `alias`, `macro` (whose body expands where it
  # is called), `alias call` (a call to a macro that writes an alias,
  # *name* being the macro) or `alias block` (a macro tag block, such as
  # `{% for %}`, that writes an alias). *text* is the alias with its value,
  # the macro's lines up to its `end`, the calling line or the block's
  # lines, from *line_number* to *last_line_number*.
  OutsideName = Struct.new(:kind, :name, :path, :line_number, :text, :last_line_number)

  # A line on which the code ends in `|`, `=`, `,` or `(`, so that the
  # expression goes on on the next line.
  CONTINUED_LINE = /[|=,(]\s*\z/.freeze
  # The word `alias` written as code, in a macro body or a tag block.
  WRITES_AN_ALIAS = /(?<![\w@$:.])alias\s/.freeze

  # Every `alias` and `macro` defined in *texts* (path => text), every call
  # to a macro that writes an alias, and every macro tag block that writes
  # one. A macro's body runs to the `end` indented like its `macro` line,
  # or to the end of the file when there is none. An alias's value runs on
  # while a bracket it opens is still open and after a line whose code ends
  # in `|`, `=`, `,` or `(`, as Crystal's parser reads it. An alias after a
  # `;` (`X = 1; alias P = Point`) is read too, its value ending at the
  # next `;`. A macro writes an alias when its body holds `alias` or calls
  # another macro that writes one.
  def self.outside_names_in(texts)
    found = texts.flat_map do |path, text|
      lines = text.lines
      lines.each_with_index.flat_map do |line, index|
        code = code_only(line)
        definitions = code.to_enum(:scan, ALIAS_DEFINITION).map { Regexp.last_match }
        if definitions.any?
          definitions.map do |definition|
            value_end = code.index(";", definition.end(0))
            if value_end
              OutsideName.new("alias", definition[1], path, index + 1, code[definition.begin(0)...value_end], index + 1)
            else
              last = alias_value_end(lines, index)
              text = code[definition.begin(0)..-1] + lines[index + 1..last].join
              OutsideName.new("alias", definition[1], path, index + 1, text, last + 1)
            end
          end
        elsif (macro_line = MACRO_NAME_LINE.match(line))
          last = index
          unless code_only(line).match?(/\bend\s*\z/)
            closing = /\A#{macro_line[1]}end\b/
            last = (index + 1...lines.size).find { |current| closing.match?(lines[current]) } || (lines.size - 1)
          end
          [OutsideName.new("macro", macro_line[2], path, index + 1, lines[index..last].join, last + 1)]
        elsif (opening = MACRO_TAG.match(line.gsub("\\{%", ""))) && %w[if unless for begin].include?(opening[1])
          block = tag_block(lines, index)
          body = lines[block.first - 1..block.last - 1].join
          WRITES_AN_ALIAS.match?(body) ? [OutsideName.new("alias block", opening[0], path, index + 1, body, block.last)] : []
        else
          []
        end
      end
    end
    macros = found.select { |outside| outside.kind == "macro" }
    writers = macros.select { |outside| WRITES_AN_ALIAS.match?(outside.text.lines.drop(1).join) }
    loop do
      more = (macros - writers).select do |outside|
        body = outside.text.lines.drop(1).join
        writers.any? { |writer| /(?<![\w@$])#{Regexp.escape(writer.name)}(?![\w?!])/.match?(body) }
      end
      break if more.empty?

      writers.concat(more)
    end
    calls = texts.flat_map do |path, text|
      text.lines.each_with_index.map do |line, index|
        next if MACRO_NAME_LINE.match?(line)

        code = code_only(line)
        writer = writers.find { |each| /(?<![\w@$])#{Regexp.escape(each.name)}(?![\w?!])/.match?(code) }
        OutsideName.new("alias call", writer.name, path, index + 1, line, index + 1) if writer
      end.compact
    end
    found + calls
  end

  # The 0-based index of the last line of the alias value that starts on
  # line *index* of *lines* (`outside_names_in`).
  def self.alias_value_end(lines, index)
    depth = 0
    last = index - 1
    loop do
      last += 1
      code = code_only(lines[last])
      depth += code.count("([{") - code.count(")]}")
      break unless lines[last + 1]
      break unless depth.positive? || CONTINUED_LINE.match?(code.rstrip)
    end
    last
  end

  # Raises when a name defined outside the region of *target*, a type
  # plant, stands for the type, so that the planted build would fail on
  # the region's own code as if something outside used the type (#2267):
  # - an `alias` whose value names the type, directly or through another
  #   such alias or macro: the compiler resolves every alias on each build;
  # - a call, on a line of the region outside `def` bodies, to a `macro`
  #   whose body names the type, directly or through another such name: it
  #   expands in the region whenever the region compiles.
  # *outside_names* comes from `outside_names_in`; a name defined in the
  # region itself is region code and is renamed with it.
  def self.refuse_outside_names(target, lines, outside_names)
    # A type or alias name may be followed by `?` (`Point?`, nilable); a
    # macro name may end in `?` or `!` itself.
    word = lambda do |name|
      last = name.split("::").last
      /(?<![\w@$])#{Regexp.escape(last)}#{last.match?(/\A[A-Z]/) ? "(?!\\w)" : "(?![\\w?!])"}/
    end
    # A block that holds the region is the region's own tag, or one around
    # it; an error there starts in the region's macro block and reads
    # MISSED (`trace_starts_in_region`).
    candidates = outside_names.reject do |outside|
      next false unless outside.path == target.path

      target.region_lines.cover?(outside.line_number) ||
        (outside.kind == "alias block" && (outside.line_number..outside.last_line_number).cover?(target.line_number))
    end
    words = [word.call(target.constant)]
    naming = []
    loop do
      found = candidates.select { |outside| !naming.include?(outside) && words.any? { |each| each.match?(outside.text) } }
      break if found.empty?

      naming.concat(found)
      words.concat(found.select { |outside| %w[alias macro].include?(outside.kind) }.map { |outside| word.call(outside.name) })
    end
    name = target.constant.split("::").last
    naming.select { |outside| outside.kind == "alias" }.each do |outside|
      raise ArgumentError, "line #{target.line_number}: #{target.description} is named by alias #{outside.name} at " \
                           "#{outside.path}:#{outside.line_number}, outside its region; the compiler resolves every alias " \
                           "on each build, so the alias would read as a use of #{name} from outside; define the alias in the region"
    end
    # A macro that writes an alias naming the type may be called anywhere
    # outside the region, where that alias would read as a use; it is
    # refused whether or not something calls it. So is a call, outside the
    # region, to a macro that writes an alias, when the call names the type
    # (`make_alias P, Point`), and a macro tag block outside the region that
    # writes an alias and names the type (`{% for %}`).
    naming.select { |outside| outside.kind == "macro" && WRITES_AN_ALIAS.match?(outside.text.lines.drop(1).join) }.each do |outside|
      raise ArgumentError, "line #{target.line_number}: #{target.description} is named by an alias that macro #{outside.name} " \
                           "at #{outside.path}:#{outside.line_number} writes, outside its region; the compiler resolves every " \
                           "alias on each build, so the alias would read as a use of #{name} from outside; define the alias in the region"
    end
    naming.select { |outside| ["alias call", "alias block"].include?(outside.kind) }.each do |outside|
      writer = outside.kind == "alias call" ? "a call to macro #{outside.name}, which writes an alias," : "the macro block #{outside.name}, which writes an alias,"
      raise ArgumentError, "line #{target.line_number}: #{target.description} is named by #{writer} at " \
                           "#{outside.path}:#{outside.line_number}, outside its region; the compiler resolves every alias on each " \
                           "build, so the alias would read as a use of #{name} from outside; define the alias in the region"
    end
    macros = naming.select { |outside| outside.kind == "macro" }
    return if macros.empty?

    lines_outside_defs(lines, target.region_lines, true).each do |number|
      code = code_only(lines.fetch(number - 1))
      called = macros.find { |outside| word.call(outside.name).match?(code) }
      next unless called

      raise ArgumentError, "line #{number}: macro #{called.name}, defined outside the region at " \
                           "#{called.path}:#{called.line_number}, names #{name}, a type this region defines; its expansion " \
                           "here would read as a use of #{name} from outside; call it from a def or write its body out " \
                           "in the region; got #{lines[number - 1].strip}"
    end
  end

  # The 1-based lines from the macro tag that opens on line *index*
  # (0-based) to the `{% end %}` that closes it, or to the end of *lines*.
  # An `{% end %}` before the opening tag on its line closes an earlier tag.
  def self.tag_block(lines, index)
    depth = 0
    index.upto(lines.size - 1) do |current|
      lines[current].gsub("\\{%", "").scan(MACRO_TAG) do |keyword, _|
        depth += 1 if %w[if unless for begin].include?(keyword)
        depth -= 1 if keyword == "end"
        depth = 0 if depth.negative? && current == index
      end
      return (index + 1)..(current + 1) if depth <= 0 && current > index
    end
    (index + 1)..lines.size
  end

  # *line* without its comment and the contents of its string, char and
  # regex literals, which keep their delimiters, so `# MAX = 3`,
  # `raise "MAX = 3"` and `/"/` define nothing and hide nothing after them.
  # A `/` starts a regex only where a value may start (`REGEX_START_AFTER`);
  # elsewhere it divides. A literal still open at the end of the line is
  # cut there.
  def self.code_only(line)
    code_and_open_literal(line).first
  end

  # `code_only` of *line*; the delimiter (`"`, `/` or a backtick) of a
  # string, regex or command literal still open at the end of the line, nil
  # when none is; and whether a `/` comes after a name and a space with no
  # space after it (`foo /ab`, `size /2`), which the compiler reads as a
  # regex when the name is a call and as a division when it is a variable.
  # Such a `/` is read as a division here; `refuse_slash_after_a_name`
  # refuses its line. A `/=` with a space after it divides in place.
  def self.code_and_open_literal(line)
    open_literal = nil
    slash_after_a_name = false
    code = +""
    position = 0
    while position < line.size
      character = line[position]
      if character == "#"
        break
      elsif character == "'" && (char_literal = line[position..-1][/\A'(?:\\.[^']*|[^'\\])'/])
        code << "''"
        position += char_literal.size
      elsif character == '"' || character == "`" || (character == "/" && REGEX_START_AFTER.match?(code))
        closing = position + 1
        closing += (line[closing] == "\\" ? 2 : 1) while closing < line.size && line[closing] != character
        code << character * 2
        open_literal = character if closing >= line.size
        position = closing + 1
      else
        if character == "/" && NAME_AND_SPACE_BEFORE.match?(code)
          after = line[position + 1..-1]
          slash_after_a_name ||= !after.match?(/\A=?\s/)
        end
        code << character
        position += 1
      end
    end
    [code, open_literal, slash_after_a_name]
  end

  # Every plant for one file's text, in line order: the first body line of
  # each `def` below 1.22, each constant and each `record`, `alias` or `enum`
  # defined there, each `class` or `struct` of a region with none of these,
  # and the first line of each region with none of these and no class.
  # Other code in a region that has a `def` or a constant (a `module` or
  # `class` line) runs at the top level, which every build reaches; a
  # constant's value is type-checked only where it is used.
  # A class or struct planted alone in its region must be defined first
  # there: one whose full path *definitions* (`definitions_in`) also finds
  # outside the region reopens a type defined elsewhere, and renaming it
  # would make a new type that no use names, so it is refused.
  # A type plant is refused as well when a name in *outside_names*
  # (`outside_names_in`) stands for its type (`refuse_outside_names`).
  def self.targets_in(path, text, definitions = definitions_in(path => text), outside_names = outside_names_in(path => text))
    lines = text.lines
    marks = below_lines(lines)
    region_lines = {}
    marks.each do |index, mark|
      first, last = region_lines[mark.region]
      region_lines[mark.region] = [[first, index + 1].compact.min, [last, index + 1].compact.max]
    end
    lines_of_region = ->(region) { region_lines[region][0]..region_lines[region][1] }
    targets = []
    regions_with_a_def = {}
    class_targets_by_region = Hash.new { |hash, region| hash[region] = [] }
    enum_end = nil
    enum_start = nil
    marks.each do |index, mark|
      refuse_unreadable_literal(lines[index], index)
      refuse_slash_and_second_statement(lines[index], index)
      refuse_slash_after_a_name(lines[index], index)
      refuse_string_past_its_line(lines[index], index)
      if enum_end
        if enum_end.match?(lines[index]) && mark.region == marks[enum_start].region
          enum_end = nil
          next
        end
        # A method in an enum is type-checked only when called, so it gets
        # its own plant; the enum's members do not.
        next unless DEF_LINE.match?(lines[index])

        targets << Target.new(path, body_start(lines, index) + 1, lines[index].strip, mark.alternative_group)
        next
      end
      type_line = TYPE_LINE.match(code_only(lines[index]))
      if type_line
        # An enum's members (`B = 1`) are not constants to plant; its plant
        # covers them, so its body is read only for `def`s up to its `end`.
        if type_line[1] == "enum" && !code_only(lines[index]).match?(/\bend\s*\z/)
          enum_end = /\A#{lines[index][/\A[ \t]*/]}end\b/
          enum_start = index
        end
        regions_with_a_def[mark.region] = true
        targets << Target.new(path, index + 1, "#{type_line[1]} #{type_line[2]}", mark.alternative_group,
                              type_line[2], type_line[1], lines_of_region.call(mark.region),
                              tag_block(lines, mark.outer_tag_index))
        next
      end
      constant = definition_on(lines[index], index)
      if constant
        regions_with_a_def[mark.region] = true
        targets << Target.new(path, index + 1, "constant #{constant}", mark.alternative_group, constant)
        next
      end
      class_line = CLASS_LINE.match(code_only(lines[index]))
      if class_line
        class_targets_by_region[mark.region] << Target.new(path, index + 1, "#{class_line[1]} #{class_line[2]}",
                                                           mark.alternative_group, class_line[2], class_line[1],
                                                           lines_of_region.call(mark.region),
                                                           tag_block(lines, mark.outer_tag_index))
        next
      end
      next unless DEF_LINE.match?(lines[index])

      regions_with_a_def[mark.region] = true
      targets << Target.new(path, body_start(lines, index) + 1, lines[index].strip, mark.alternative_group)
    end
    if enum_end
      raise ArgumentError, "line #{enum_start + 1}: no `end` at the enum's indentation in its region; " \
                           "indent the enum's `end` like its `enum` line"
    end
    first_mark_of_region = {}
    marks.each { |index, mark| first_mark_of_region[mark.region] ||= [index, mark] }
    first_mark_of_region.each do |region, (index, mark)|
      next if regions_with_a_def[region]

      # A class or struct with no `def` runs nothing when the build reaches
      # its line, so its region plants its name instead of its first line.
      if class_targets_by_region.key?(region)
        full_paths = full_paths_in(lines)
        class_targets_by_region[region].each { |target| refuse_reopening(target, definitions, full_paths[target.line_number]) }
        targets.concat(class_targets_by_region[region])
        next
      end
      targets << Target.new(path, index + 1, "code: #{lines[index].strip}", mark.alternative_group)
    end
    targets.select(&:type_keyword).each { |target| refuse_outside_names(target, lines, outside_names) }
    targets.sort_by(&:line_number)
  end

  # Raises when the class or struct of *target*, whose full path is
  # *full_path* (`full_paths_in`), is defined anywhere outside its region
  # (`definitions_in`): in `src/`, in a shard under `lib/` or in the
  # standard library. A type of the same short name in another namespace
  # (`Crystal::Config` for `Amber::Config`) is another type and does not
  # count (#2270). A path read wrongly can only leave a reopening planted,
  # which reads MISSED: the rename makes a new type that no use names.
  def self.refuse_reopening(target, definitions, full_path)
    elsewhere = definitions[full_path].find do |path, line_number|
      path != target.path || !target.region_lines.cover?(line_number)
    end
    return unless elsewhere

    raise ArgumentError, "line #{target.line_number}: #{target.description} reopens a type defined at " \
                         "#{elsewhere.join(":")}; give its region a `def`, or define the type first in the region"
  end

  # The absolute source folders of *compiler*'s `CRYSTAL_PATH`, the
  # standard library's among them. The relative `lib` entry is the shards
  # folder, which `targets` reads itself. Raises when the compiler names no
  # such folder, since reopenings of standard-library types would then go
  # unseen.
  def self.standard_library_folders(compiler)
    output, status = Open3.capture2(compiler, "env", "CRYSTAL_PATH")
    folders = output.strip.split(File::PATH_SEPARATOR).select do |folder|
      folder.start_with?(File::SEPARATOR) && Dir.exist?(folder)
    end
    return folders if status.success? && !folders.empty?

    raise ArgumentError, "#{compiler} env CRYSTAL_PATH named no source folder; got #{output.strip.inspect}"
  end

  # Every plant in `src/` under *root*. Type and namespace definitions are
  # indexed from `src/`, from each shard's `lib/*/src` and from
  # *list_of_library_folders* (`standard_library_folders`), so that a class
  # alone in its region that reopens any of them is refused
  # (`refuse_reopening`). Aliases and macros are indexed from `src/` only
  # (`refuse_outside_names`): a shard or the standard library cannot name a
  # type of `src/` except through a macro argument, which is region text
  # the plant renames.
  def self.targets(root = ROOT, list_of_library_folders = [])
    texts = Dir.glob("src/**/*.cr", base: root).sort.map { |path| [path, File.read(File.join(root, path))] }.to_h
    library_texts = Dir.glob("lib/*/src/**/*.cr", base: root).sort.map { |path| [path, File.read(File.join(root, path))] }
    list_of_library_folders.each do |folder|
      Dir.glob("**/*.cr", base: folder).sort.each do |path|
        library_texts << [File.join(folder, path), File.read(File.join(folder, path))]
      end
    end
    definitions = definitions_in(texts.merge(library_texts.to_h))
    outside_names = outside_names_in(texts)
    texts.flat_map do |path, text|
      next [] unless ANY_VERSION_CHECK.match?(text) || VERSION_READ.match?(text)

      targets_in(path, text, definitions, outside_names)
    end
  end

  # *text* with the call `amber_floor_probe_<id>` on its own line before
  # *line_number*, indented like that line; for a constant target, with the
  # constant's definition renamed so that any use of it fails; for a type
  # target, with the type's bare name on *region_lines* renamed, its
  # definition and its uses alike, except on `def` lines and in `def`
  # bodies (`lines_outside_defs`), after refusing any use of the name
  # behind a namespace in the region, a definition written with its
  # namespace (`class HTTP::Store`) included (`refuse_qualified_self_reference`).
  def self.planted(text, line_number, id, constant = nil, type_keyword = nil, region_lines = line_number..line_number)
    lines = text.lines
    if type_keyword
      name = constant.split("::").last
      lines.fetch(line_number - 1) # raises IndexError when the definition line is not in the text
      refuse_qualified_self_reference(lines, name, region_lines)
      refuse_macro_built_names(lines, region_lines)
      use = /(?<!\w)#{Regexp.escape(name)}(?!\w)/
      lines_outside_defs(lines, region_lines).each do |number|
        lines[number - 1] = lines[number - 1].gsub(use) { |found| "#{found}_AMBER_FLOOR_PROBE_#{id}" }
      end
      return lines.join
    end
    if constant
      definition = /(?<![\w:])#{Regexp.escape(constant)}(?=\s*=(?![=~>]))/
      lines[line_number - 1] = lines.fetch(line_number - 1).sub(definition, "#{constant}_AMBER_FLOOR_PROBE_#{id}")
      return lines.join
    end
    indent = lines.fetch(line_number - 1)[/\A[ \t]*/]
    lines.insert(line_number - 1, "#{indent}#{PROBE_PREFIX}#{id}\n")
    lines.join
  end

  # Raises when a line of *region_lines*, `def` lines and bodies included,
  # writes the type *name* behind a namespace (`HTTP::Point`, `::Point`,
  # `IO::Point`), or a namespace before any macro expression (`Amber::{{`),
  # whatever name it builds; spaces after the `::` count too.
  # Such a reference may name this type under a path the plant cannot work
  # out, so it would stay as written and fail the build as if the region
  # were reached; or it may name another type, which a rename would break
  # the same way. The raw line is read, strings and comments included,
  # because an interpolation (`"#{Amber::Point.new}"`) or a macro string
  # (`{{ "Amber::Point".id }}`) is code the compiler types.
  def self.refuse_qualified_self_reference(lines, name, region_lines)
    qualified = /::\s*#{Regexp.escape(name)}(?!\w)/
    region_lines.each do |number|
      line = lines.fetch(number - 1)
      if qualified.match?(line)
        raise ArgumentError, "line #{number}: write `#{name}` without a namespace inside the region that defines it; got #{line.strip}"
      end
      if line.match?(/::\s*\{\{/)
        raise ArgumentError, "line #{number}: a namespace followed by a macro expression; write the type name out; got #{line.strip}"
      end
    end
  end

  # Raises when a line of a type's region outside `def` bodies holds a
  # macro expression or `parse_type`, which may build the type's name
  # where neither the rename nor `refuse_qualified_self_reference` sees it
  # (`{{ ("Amber::Poi" + "nt").id }}`, `{{ NAME.id }}`), or a `macro`
  # definition, whose body expands where the macro is called, in the
  # region or outside it, so a rename there cannot follow its uses.
  def self.refuse_macro_built_names(lines, region_lines)
    lines_outside_defs(lines, region_lines, true).each do |number|
      line = lines.fetch(number - 1)
      if MACRO_LINE.match?(line)
        raise ArgumentError, "line #{number}: define this macro outside the version region of a type; got #{line.strip}"
      end
      next unless line.include?("{{") || line.match?(/\bparse_type\b/)

      raise ArgumentError, "line #{number}: write the type name out instead of building it with a macro " \
                           "in the region that defines it; got #{line.strip}"
    end
  end

  # The line numbers of *region_lines* that are neither a `def` line nor
  # inside a `def` body, which ends at the `end` indented like its `def`.
  # A one-line or abstract `def` covers only its own line. A body whose
  # `end` is not in the region is refused. With *keep_def_lines*, the
  # `def` lines themselves are kept and only the bodies are left out.
  def self.lines_outside_defs(lines, region_lines, keep_def_lines = false)
    kept = []
    def_end = nil
    def_start = nil
    region_lines.each do |number|
      line = lines[number - 1]
      if def_end
        def_end = nil if def_end.match?(line)
        next
      end
      if ANY_DEF_LINE.match?(line)
        one_line = line.match?(/\babstract\s/) || code_only(line).match?(/\bend\s*\z/)
        unless one_line
          def_end = /\A#{line[/\A[ \t]*/]}end\b/
          def_start = number
        end
        kept << number if keep_def_lines
        next
      end
      kept << number
    end
    raise ArgumentError, "line #{def_start}: no `end` at the def's indentation in its region" if def_end

    kept
  end

  # A call plant is reached when the compiler names it; a constant plant
  # when the compiler cannot find the constant a use names, with or without
  # its namespace. A type plant renames every use in its region, so that
  # error comes from a use outside it, unless the error's trace starts in
  # the region's own code (`trace_starts_in_region`): then nothing outside
  # needed the type for the build to fail there (#2267).
  # An output that names the type but holds no trace frame cannot show
  # where its error started, so it reads MISSED.
  def self.reached?(output, target, id)
    return output.include?("#{PROBE_PREFIX}#{id}") unless target.constant
    return false unless names_constant?(output, target)
    return true unless target.type_keyword

    trace_frame(output) && !trace_starts_in_region(output, target)
  end

  # The first `In <file>:<line>:<column>` line of *output*, colors removed.
  def self.trace_frame(output)
    TRACE_FRAME.match(output.gsub(/\e\[[0-9;]*m/, ""))
  end

  # Whether *output* says the compiler cannot find *target*'s constant, by
  # its last segment, with or without a namespace.
  def self.names_constant?(output, target)
    output.match?(/undefined constant (?:[\w:]*::)?#{target.constant.split("::").last}(?![\w])/)
  end

  # The place (`path:line`) of the first, outermost frame of the
  # `--error-trace` *output* when it lies in the planted file inside the
  # macro tag that holds *target*'s region (`Target#macro_block`, or the
  # region's lines when there is none), nil otherwise. A trace that starts
  # there began with the region's own code: a macro call expanded in it, a
  # class variable's value or a top-level call there.
  def self.trace_starts_in_region(output, target)
    frame = trace_frame(output)
    return nil unless frame

    path = frame[1]
    in_file = path == target.path || path.end_with?("/#{target.path}")
    in_file && (target.macro_block || target.region_lines).cover?(frame[2].to_i) ? "#{path}:#{frame[2]}" : nil
  end

  # Why a plant whose build gave *output* and *status* reads MISSED.
  def self.missed_reason(output, status, target)
    return "the build passed" if status.success?

    named = target.type_keyword && names_constant?(output, target)
    return "the error names the type but its trace has no `In <file>:<line>:<column>` frame" if named && !trace_frame(output)

    started = named && trace_starts_in_region(output, target)
    return "the first error starts in the region's own code at #{started}; only a use from outside counts" if started

    "another error: #{output.lines.last.to_s.strip}"
  end

  # The floor build of *entry* in *tree*, with the full error trace that
  # `trace_starts_in_region` reads.
  def self.build(compiler, tree, cache, entry)
    Open3.capture2e({"CRYSTAL_CACHE_DIR" => cache}, compiler, "build", "--no-codegen", "--error-trace", entry, chdir: tree)
  end

  # Prints one line per plant and a summary; a plant counts as missed when
  # the build did not name it, unless it is one of a tag's alternative
  # branches and another branch of that tag was reached. Returns the exit
  # code.
  def self.report(results, out)
    reached_groups = results.select { |target, reached, _| reached && target.alternative_group }
                            .map { |target, _, _| [target.path, target.alternative_group] }
    missed = 0
    results.each do |target, reached, reason|
      place = "#{target.path}:#{target.line_number} #{target.description}"
      if reached
        out.puts "reached #{place}"
      elsif target.alternative_group && reached_groups.include?([target.path, target.alternative_group])
        out.puts "other   #{place} (another branch of the same tag compiles on this Crystal and was reached)"
      else
        missed += 1
        out.puts "MISSED  #{place} (#{reason})"
      end
    end
    out.puts "#{results.size} plants, #{missed} missed"
    missed.zero? ? 0 : 1
  end

  def self.run(compiler, entry = ENTRY, out = $stdout, root = ROOT)
    if targets(root).empty?
      out.puts "no code below Crystal 1.22 found in src/; the region finder needs checking"
      return 1
    end
    list_of_targets = targets(root, standard_library_folders(compiler))
    Dir.mktmpdir("floor-build-reach") do |scratch|
      tree = File.join(scratch, "tree")
      FileUtils.mkdir_p(File.join(tree, "scripts"))
      %w[src lib shard.yml shard.lock].each { |tree_entry| FileUtils.cp_r(File.join(root, tree_entry), tree) }
      FileUtils.cp_r(File.join(root, File.dirname(ENTRY)), File.join(tree, "scripts"))
      FileUtils.cp_r(File.join(root, entry), File.join(tree, entry)) unless File.exist?(File.join(tree, entry))
      cache = File.join(scratch, "cache")
      output, status = build(compiler, tree, cache, entry)
      unless status.success?
        out.puts "the clean tree does not build:", output.lines.last(5)
        return 1
      end
      results = list_of_targets.each_with_index.map do |target, id|
        file = File.join(tree, target.path)
        original = File.read(file)
        File.write(file, planted(original, target.line_number, id, target.constant, target.type_keyword,
                                  target.region_lines || (target.line_number..target.line_number)))
        output, status = build(compiler, tree, cache, entry)
        File.write(file, original)
        [target, reached?(output, target, id), missed_reason(output, status, target)]
      end
      report(results, out)
    end
  end
end

if $PROGRAM_NAME == __FILE__
  if ARGV == ["--list"]
    FloorBuildReach.targets.each { |target| puts "#{target.path}:#{target.line_number} #{target.description}" }
  elsif ARGV.size == 2 && ARGV.first == "--compiler"
    exit FloorBuildReach.run(ARGV.last)
  elsif ARGV.size == 4 && ARGV[0] == "--compiler" && ARGV[2] == "--entry"
    exit FloorBuildReach.run(ARGV[1], ARGV[3])
  else
    warn "usage: check_floor_build_reach.rb --list | --compiler PATH_TO_CRYSTAL_1_20 [--entry FILE]"
    exit 2
  end
end
