# frozen_string_literal: true

require "json"
require "yaml"
require "tempfile"
require "shellwords"

class InstallSet
  REPOS = {"amber" => "amberframework/amber", "grant" => "crimson-knight/grant",
           "asset_pipeline" => "amberframework/asset_pipeline"}.freeze
  SHA = /\A[a-f0-9]{40}\z/
  NUMBER = /0|[1-9]\d*/
  VERSION = /\A(#{NUMBER})\.(#{NUMBER})\.(#{NUMBER})(?:-([a-z]+)\.(#{NUMBER})(?:\.([1-9]\d*))?)?\z/
  LOCK_VERSION = /\A\d+[-.][-.a-zA-Z\d]+\z/
  USAGE = "Usage: ruby #{Shellwords.escape($PROGRAM_NAME)} --library amber|grant|asset_pipeline --commit SHA --notes FILE [--follows LIB=VERSION@SHA]... > report.md"
  PROBE = <<~CRYSTAL
    require "amber"
    require "grant"
    require "asset_pipeline"

    _ = {Amber::Schema::Definition, Grant::Base, AssetPipeline::StaticAssets::Compiler}
    STDOUT.puts "Install set OK"
  CRYSTAL

  Pin = Struct.new(:version, :commit)
  Result = Struct.new(:state, :output, :reason, :diagnostics)
  class Invalid < StandardError; end
  class Stop < StandardError; end
  class Failed < Stop; end

  def self.run(args)
    options = {}
    follows = {}
    args.each_slice(2) do |key, value|
      raise Invalid if !value || value.empty? || value.start_with?("--") || !value.valid_encoding?
      if key == "--follows"
        lib, rest = value.split("=", 2)
        version, sha = rest.to_s.split("@", 2)
        raise Invalid unless REPOS.key?(lib) && !follows.key?(lib) && order(version) && SHA.match?(sha)
        follows[lib] = Pin.new(version, sha)
      else
        raise Invalid unless %w[--library --commit --notes].include?(key) && !options.key?(key)
        options[key] = value
      end
    end
    lib = options["--library"]
    raise Invalid unless REPOS.key?(lib) && !follows.key?(lib) && SHA.match?(options["--commit"]) && options["--notes"]
    new(lib, options["--commit"], follows).check(options["--notes"])
  rescue Invalid
    warn USAGE
    2
  end

  # A named follow-up is always tried, also when the released set passes.
  def self.decide(released, proposed, errors)
    return :stop if released == :stop
    return released == :pass ? :released : :stop if errors.empty?
    return :retry if proposed == :pending
    proposed == :pass && errors.none? ? :coordinated : :stop
  end

  # Minecart orders N.N.N[-word.N[.N]] numerically only within Int32.
  # It reads beta.26.0 as beta.26, so the last number starts at 1.
  def self.order(version)
    return unless (match = VERSION.match(version))
    major, minor, patch, word, number, repair = match.captures
    key = [major.to_i, minor.to_i, patch.to_i, word ? 0 : 1, word, number.to_i, repair.to_i]
    raise Invalid if key.grep(Integer).max > 2_147_483_647
    key
  end

  # Returns one error or nil per follow-up, preserving how many were requested.
  def self.follow_up_error(lib, version, latest, notes)
    newer = (order(version) <=> order(latest)).positive?
    return "follows: #{lib} #{version} must be newer than #{latest}" unless newer
    required = "Released next: #{lib} #{version}"
    "notes: missing line\n#{required}" unless notes.split(/\r?\n/).any? { |line| line.gsub(/\A +| +\z/, "") == required }
  end

  def initialize(lib, commit, follows)
    @lib, @commit, @follows = lib, commit, follows
    @pins = {lib => Pin.new("candidate", commit)}
    @steps, @details, @failures = [], [], []
  end

  def check(path)
    verdict = evaluate(path)
    message = case verdict
              when :released then "PASS — released set"
              when :coordinated then "PASS — follows " + @follows.map { |lib, pin| "#{lib} #{pin.version}" }.join(", ")
              else "STOP — #{@failures.last.lines.first.chomp}"
              end
    body = ["# #{message}", "", "#{Time.now.utc.strftime('%F')} UTC · Candidate #{@lib} #{@commit}", "",
            *@details, "", "| Step | Result | Seconds |", "| --- | --- | ---: |", *@steps]
    @failures.each { |failure| body.concat(["", "    " + failure.gsub("\n", "\n    ")]) }
    puts body.join("\n")
    $stdout.flush
    return 0 unless verdict == :stop
    warn "STOP — #{@failures.join("\n")}"
    1
  rescue SystemCallError, IOError => e
    warn "STOP — report: #{e.message}"
    1
  end

  def read_file(path)
    File.open(path, File::RDONLY | File::NONBLOCK) do |io|
      raise IOError unless io.stat.file?
      text = io.read.force_encoding("UTF-8")
      raise Stop, "invalid UTF-8" unless text.valid_encoding?
      text
    end
  rescue SystemCallError, IOError
    raise Stop, "expected a regular file"
  end

  def evaluate(path)
    notes = step("notes") { read_file(path) }
    REPOS.each { |lib, repo| @pins[lib] = newest(lib, repo) unless lib == @lib }
    describe("Released", @pins)
    [%w[minecart --version], %w[crystal-alpha --version], %w[uname -sr]].each do |argv|
      version = step(argv.join(" "), argv) do |output|
        raise Stop, "empty version" if output.strip.empty?
        output.strip.lines.first.chomp
      end
      @details << "- #{argv.first} #{version}"
    end
    errors = @follows.map do |lib, pin|
      self.class.follow_up_error(lib, pin.version, @pins.fetch(lib).version, notes)
    end
    released = attempt("released", @pins)
    decision = self.class.decide(released, :pending, errors)
    return decision unless decision == :retry

    pins = @pins.merge(@follows)
    describe("Proposed", pins)
    proposed = attempt("proposed", pins)
    @failures.concat(errors.compact) if proposed == :pass
    self.class.decide(released, proposed, errors)
  rescue Stop, SystemCallError, IOError => e
    @failures << "preparation: #{e.message}" unless e.is_a?(Stop)
    :stop
  end

  def describe(label, pins)
    @details << "## #{label}"
    pins.each { |lib, pin| @details << "- #{lib} #{pin.version} @ #{pin.commit}" }
  end

  def newest(lib, repo)
    base = "repos/#{repo}"
    tag = step("#{lib} releases", ["gh", "api", "--paginate", "--slurp", "#{base}/releases?per_page=100"]) do |out|
      pages = JSON.parse(out)
      raise Stop, "invalid pages" unless pages.is_a?(Array) && pages.all?(Array)
      known, other = {}, []
      pages.flatten(1).each do |row|
        raise Stop, "invalid release" unless row.is_a?(Hash) && [true, false].include?(row["draft"])
        next if row["draft"]
        value = row["tag_name"]
        raise Stop, "invalid tag" unless value.is_a?(String) && !value.strip.empty?
        key = value.start_with?("v") && self.class.order(value.delete_prefix("v"))
        key ? known[value] = key : other << value
      rescue Invalid
        raise Stop, "unsupported tag #{value}"
      end
      latest, best = known.max_by(&:last)
      other.each do |value|
        major = value[/\Av?(\d+)/, 1]
        raise Stop, "unsupported tag #{value}" if major && (!latest || major.to_i >= best.first)
      end
      latest || raise(Stop, "no published version")
    end
    endpoint = "#{base}/git/ref/tags/#{tag}"
    seen = {}
    loop do
      type, sha = step("#{lib} #{tag}", ["gh", "api", endpoint]) do |out|
        data = JSON.parse(out)
        obj = data["object"] if data.is_a?(Hash)
        raise Stop, "invalid tag object" unless obj.is_a?(Hash) && %w[commit tag].include?(obj["type"])
        id = obj["sha"]
        raise Stop, "invalid tag SHA" unless id.is_a?(String) && SHA.match?(id)
        raise Stop, "tag cycle" if seen[id]
        [obj["type"], id]
      end
      return Pin.new(tag.delete_prefix("v"), sha) if type == "commit"
      seen[sha] = true
      endpoint = "#{base}/git/tags/#{sha}"
    end
  end

  def attempt(label, pins)
    Dir.mktmpdir("install-set") do |dir|
      manifest = +"name: install_set\nversion: 0.1.0\ndependencies:\n"
      pins.each do |lib, pin|
        manifest << "  #{lib}:\n    github: #{REPOS.fetch(lib)}\n    commit: '#{pin.commit}'\n"
      end
      files = %w[shard.yml shard.lock].map { |name| File.join(dir, name) }
      File.write(files.first, manifest)
      File.write(File.join(dir, "probe.cr"), PROBE)
      step("#{label} lock", %w[minecart lock], dir, 180)
      lock = step("#{label} lock evidence") { read_lock(files.last, pins) }
      step("#{label} install", %w[minecart install --frozen --skip-ai-docs], dir, 300)
      step("#{label} installed pins") do
        raise Stop, "verified pins changed" unless files.map { |path| read_file(path) } == [manifest, lock]
      end
      step("#{label} build", %w[crystal-alpha build probe.cr -Dwithout_mt -o probe], dir, 600)
      step("#{label} run", ["./probe"], dir, 10) do |out|
        raise Failed, "unexpected output" unless out == "Install set OK\n"
      end
    end
    :pass
  rescue Failed
    :fail
  end

  def read_lock(path, pins)
    text = read_file(path)
    lock = YAML.safe_load(text)
    shards = lock["shards"] if lock.is_a?(Hash)
    raise Stop, "invalid lock" unless shards.is_a?(Hash)
    (pins.keys + %w[beryl mica]).each do |lib|
      entry = shards[lib]
      raw = entry.is_a?(Hash) && entry["version"]
      version, _, commit = raw.partition("+git.commit.") if raw.is_a?(String)
      raise Stop, "missing #{lib} version" unless LOCK_VERSION.match?(version)
      pin = pins[lib]
      raise Stop, "wrong #{lib} commit" if pin && commit != pin.commit
      raise Stop, "wrong #{lib} version #{version}" if pin && pin.equal?(@follows[lib]) && version != pin.version
      @details << "- Locked #{lib} #{version}"
    end
    text
  end

  def step(label, argv = nil, dir = ".", seconds = 30)
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = execute(argv, dir, seconds) if argv
    raise Stop, result.reason if result && result.state == :stop
    raise Failed, result.reason if result && result.state == :fail
    value = yield(result && result.output) if block_given?
    passed = true
    value
  rescue Stop, JSON::ParserError, Psych::Exception, SystemCallError, IOError => e
    tail = result && [result.output, result.diagnostics].join.lines.last(20).join.chomp
    reason = e.is_a?(JSON::ParserError) ? "invalid JSON" : e.message
    @failures << ["#{label}: #{reason}", tail].compact.reject(&:empty?).join("\n")
    raise if e.is_a?(Failed)
    raise Stop
  ensure
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
    @steps << format("| %s | %s | %.3f |", label, passed ? "OK" : "FAIL", elapsed)
  end

  # Files avoid pipe deadlocks when a descendant inherits the writer.
  def execute(argv, dir, seconds)
    env = %w[SHARDS_OVERRIDE SHARDS_OPTS SHARDS_INSTALL_PATH CRYSTAL_PATH CRYSTAL_OPTS GH_HOST].product([nil]).to_h
    Tempfile.create("install-out") do |out|
      Tempfile.create("install-err") do |err|
        pid = Process.spawn(env, *argv, chdir: dir, pgroup: true, in: File::NULL, out: out, err: err)
        child = Process.detach(pid)
        begin
          finished = child.join(seconds)
        ensure
          begin
            Process.kill("KILL", -pid)
          rescue Errno::ESRCH
          end
          status = child.value
        end
        output, diagnostics = [out, err].map { |io| io.rewind; io.read.force_encoding("UTF-8").scrub }
        return Result.new(:stop, output, "timeout after #{seconds}s", diagnostics) unless finished
        return Result.new(:pass, output, nil, diagnostics) if status.success?
        code = status.exitstatus
        state = status.signaled? || [126, 127].include?(code) ? :stop : :fail
        Result.new(state, output, "exit #{code || "signal #{status.termsig}"}", diagnostics)
      end
    end
  end
end

exit InstallSet.run(ARGV) if __FILE__ == $PROGRAM_NAME
