# frozen_string_literal: true

require "open3"
require "psych"
require "tmpdir"

# Read actual uses nodes so shell text and YAML comments cannot supply a pin.
module ActionPins
  SHA = /\A[0-9a-f]{40}\z/
  TAG = /\Av\d+\.\d+\.\d+\z/
  REFERENCE = %r{\A([\w.-]+/[\w.-]+)(?:/[\w./-]+)?@([0-9a-f]{40})\z}

  def self.resolve(remote, tag)
    ref = "refs/tags/#{tag}"
    text, _, status = Open3.capture3({"GIT_TERMINAL_PROMPT" => "0"}, "git", "ls-remote", "--tags", remote, ref, "#{ref}^{}", chdir: Dir.tmpdir)
    return unless status.success?

    rows = text.lines.map(&:split)
    direct = rows.select { |_, name| name == ref }
    peeled = rows.select { |_, name| name == "#{ref}^{}" }
    return unless direct.size == 1 && peeled.size <= 1 && rows.all? { |row| row.size == 2 && SHA.match?(row.first) }

    (peeled.first || direct.first).first
  rescue SystemCallError
    nil
  end

  def self.check(files, lookup = method(:resolve))
    errors = []
    pins = []
    files.each do |file|
      source = File.read(file)
      lines = source.lines
      Psych.parse_stream(source).each do |node|
        next unless node.mapping?
        node.children.each_slice(2) do |key, value|
          next unless key.scalar? && key.value == "uses"
          action = value.scalar? ? value.value : ""
          next if action.start_with?("./")

          where = "#{file}:#{key.start_line + 1}: #{action}"
          match = REFERENCE.match(action)
          label = lines.fetch(value.end_line)[value.end_column..-1].to_s[/\A\s*#\s*(\S+)/, 1]
          if !match
            errors << "#{where} expected full SHA"
          elsif !label || !TAG.match?(label)
            errors << "#{where} expected version # vX.Y.Z"
          else
            pins << [where, match[1], match[2], label]
          end
        end
      end
    rescue Psych::SyntaxError, SystemCallError => error
      errors << "#{file}: cannot read workflow (#{error.class})"
    end
    pins.group_by { |_, repo, _, tag| [repo, tag] }.each do |(repo, tag), sites|
      commit = lookup.call("https://github.com/#{repo}.git", tag)
      sites.each do |where, _, pin, _|
        next if pin == commit
        errors << "#{where} # #{tag} #{commit ? "resolves to #{commit}" : "lookup failed"}"
      end
    end
    errors << "no external action pins" if errors.empty? && pins.empty?
    errors
  end
end

if $PROGRAM_NAME == __FILE__
  errors = ActionPins.check(Dir[".github/workflows/*.{yml,yaml}"].sort)
  abort errors.join("\n") unless errors.empty?
  puts "All external action pins match their release tags."
end
