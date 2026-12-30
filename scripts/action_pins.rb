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
    text, _, status = Open3.capture3({"GIT_TERMINAL_PROMPT" => "0"}, "git", "-c", "http.lowSpeedLimit=1",
                                    "-c", "http.lowSpeedTime=30", "ls-remote", "--tags", "--",
                                    remote, ref, "#{ref}^{}", chdir: Dir.tmpdir)
    return unless status.success?

    rows = text.lines.map(&:split)
    direct = rows.select { |_, name| name == ref }
    peeled = rows.select { |_, name| name == "#{ref}^{}" }
    return unless direct.size == 1 && peeled.size <= 1 && rows.size == direct.size + peeled.size
    return unless rows.all? { |row| row.size == 2 && SHA.match?(row.first) }

    (peeled.first || direct.first).first
  rescue SystemCallError
    nil
  end

  def self.check(files, lookup = method(:resolve))
    errors = []
    pins = []
    files.each do |file|
      # Read bytes so a caller's internal encoding cannot transcode the file.
      source = File.binread(file).force_encoding(Encoding::UTF_8)
      unless source.valid_encoding?
        errors << "#{file}: invalid UTF-8"
        next
      end
      stream = Psych.parse_stream(source)
      lines = source.split(/\r\n|[\r\n\u0085\u2028\u2029]/, -1)
      stream.each do |node|
        next unless node.mapping?
        node.children.each_slice(2) do |key, value|
          next unless key.scalar? && key.value == "uses"
          unless value.scalar? && value.start_line == key.start_line && value.end_line == value.start_line
            errors << "#{file}:#{key.start_line + 1}: expected single-line uses value"
            next
          end
          action = value.value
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
    return errors unless errors.empty?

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
  workflows = Dir[".github/workflows/*.{yml,yaml}"]
  abort "no external action pins" if workflows.empty?
  composites = Dir[".github/actions/**/action.{yml,yaml}"]
  errors = ActionPins.check((workflows + composites).sort)
  abort errors.join("\n") unless errors.empty?
  puts "All external action pins match their release tags."
end
