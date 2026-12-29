# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "rbconfig"
require "shellwords"
require "tmpdir"
require_relative "check_install_set"

class CheckInstallSetTest < Minitest::Test
  Subject = InstallSet
  SOURCE = File.join(__dir__, "check_install_set.rb")
  A, G, P, T, F, H = ("a".."f").map { |c| c * 40 }
  BASE = ["--library", "amber", "--commit", A, "--notes", "notes"]
  FOLLOW = ["--follows", "asset_pipeline=0.45.0@#{F}"]
  BOTH = FOLLOW + ["--follows", "grant=0.33.0@#{H}"]
  USAGE = "Usage: ruby #{Shellwords.escape($PROGRAM_NAME)} --library amber|grant|asset_pipeline --commit SHA --notes FILE [--follows LIB=VERSION@SHA]... > report.md\n"
  CONFLICT = "Grant 0.32.6 requires Beryl 0.2.14\nasset_pipeline 0.44.3 requires Beryl 0.2.10"
  LOCK_ERROR = "released lock: exit 7\n#{CONFLICT}"
  LOOKUP = [
    ["gh", "api", "--paginate", "--slurp", "repos/crimson-knight/grant/releases?per_page=100"],
    ["gh", "api", "repos/crimson-knight/grant/git/ref/tags/v0.32.6"],
    ["gh", "api", "repos/crimson-knight/grant/git/tags/#{T}"],
    ["gh", "api", "--paginate", "--slurp", "repos/amberframework/asset_pipeline/releases?per_page=100"],
    ["gh", "api", "repos/amberframework/asset_pipeline/git/ref/tags/v0.44.3"],
    ["minecart", "--version"], ["crystal-alpha", "--version"], ["uname", "-sr"]
  ]
  BUILD = [%w[minecart lock], %w[minecart install --frozen --skip-ai-docs],
           %w[crystal-alpha build probe.cr -Dwithout_mt -o probe], ["./probe"]]
  PROBE = <<~CRYSTAL
    require "amber"
    require "grant"
    require "asset_pipeline"

    _ = {Amber::Schema::Definition, Grant::Base, AssetPipeline::StaticAssets::Compiler}
    STDOUT.puts "Install set OK"
  CRYSTAL

  def test_beta_26_1_names_the_asset_pipeline_follow_up
    notes = File.read(File.expand_path("../RELEASE_NOTES_V2_BETA26_1.md", __dir__))
    assert_nil InstallSet.follow_up_error("asset_pipeline", "0.45.0", "0.44.3", notes)
  end

  def teardown
    FileUtils.remove_entry(@home)
  end

  def setup
    @home = Dir.mktmpdir("install_set")
    @env = {"HOME" => @home}
    @env["PATH"] = @env["TMPDIR"] = @home
    @process = {}
    @notes = "Released next: asset_pipeline 0.45.0\nReleased next: grant 0.33.0"
    @env["SETTINGS"] = SETTINGS.join(" ")
    SETTINGS.each { |name| @env[name] = "inherited" }
    @replies = [[pages("v0.32.5", "v0.32.6")], [object("tag", T)], [object("commit", G)],
                [pages("v0.44.3", "v0.44.2")], [object("commit", P)],
                ["Minecart 14\n"], ["Crystal 1.22.3\nLLVM\n"], ["Darwin 25.1\n"]]
  end

  def pages(one, two)
    JSON.generate([[{"tag_name"=>one, "draft"=>false}, {"tag_name"=>"v9.0.0", "draft"=>true}],
                   [{"tag_name"=>two, "draft"=>false, "prerelease"=>true}]])
  end

  def object(type, sha)
    JSON.generate("object"=>{"type"=>type, "sha"=>sha})
  end

  # The versions that the commits carry in these tests.
  VERSIONS = {P=>"0.44.2", F=>"0.45.0", G=>"0.32.6", H=>"0.33.0"}.freeze

  def lock(ap = P, grant = G, version = VERSIONS.fetch(ap))
    <<~YAML
      version: 2.0
      shards:
        amber: {version: 2.0.0-beta.26.1+git.commit.#{A}}
        grant: {version: #{VERSIONS.fetch(grant)}+git.commit.#{grant}}
        asset_pipeline: {version: #{version}+git.commit.#{ap}}
        beryl: {version: 0.2.14}
        mica: {version: 0.10.6}
    YAML
  end

  def success(ap = P, grant = G, version = VERSIONS.fetch(ap))
    [["", 0, lock(ap, grant, version)], [""], [""], ["Install set OK\n"]]
  end

  def manifest(ap = P, grant = G)
    <<~YAML
      name: install_set
      version: 0.1.0
      dependencies:
        amber:
          github: amberframework/amber
          commit: '#{A}'
        grant:
          github: crimson-knight/grant
          commit: '#{grant}'
        asset_pipeline:
          github: amberframework/asset_pipeline
          commit: '#{ap}'
    YAML
  end

  def test_decision_table
    # Released rows × proposed columns. Each cell covers absent, incomplete and ready follow-ups.
    table = {
      pass: [[:released, :retry, :retry], [:released, :stop, :coordinated],
             [:released, :stop, :stop], [:released, :stop, :stop]],
      stop: Array.new(4, [:stop, :stop, :stop]),
      fail: [[:stop, :retry, :retry], [:stop, :stop, :coordinated],
             [:stop, :stop, :stop], [:stop, :stop, :stop]]
    }
    rows = [["1.0.0-rc.8", :stale, :stale, :stale],
            ["1.0.0-rc.9", :stale, :stale, :stale],
            ["1.0.0-rc.10", :ready, :missing, :missing]]
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    cases = %w[grant asset_pipeline].map do |lib|
      rows.flat_map do |version, *states|
        ["Released next: #{lib} #{version}", "", "Released next: amber #{version}"].zip(states).map do |line, state|
          [lib, version, line, state]
        end
      end
    end
    combinations = [[]] + cases.flatten(1).map { |item| [item] } + cases.first.product(cases.last)
    count = 0
    table.each do |released, row|
      [:pending, :pass, :fail, :stop].zip(row).each do |proposed, outcomes|
        combinations.each do |list|
          notes = list.map { |item| item[2] }.join("\r\n")
          expected = list.map do |lib, version, _, state|
            case state
            when :stale then "follows: #{lib} #{version} must be newer than 1.0.0-rc.9"
            when :missing then "notes: missing line\nReleased next: #{lib} #{version}"
            end
          end
          actual = list.map { |lib, version,| Subject.follow_up_error(lib, version, "1.0.0-rc.9", notes) }
          column = {[]=>0, [nil]=>2, [nil, nil]=>2}.fetch(expected, 1)
          assert_equal [expected, outcomes.fetch(column)], [actual, Subject.decide(released, proposed, actual)],
                       [released, proposed, list].inspect
          count += 1
        end
      end
    end
    assert_equal 1200, count
    puts format("Install set walk %d cases in %.6fs", count, Process.clock_gettime(Process::CLOCK_MONOTONIC) - start)
  end

  def test_shards_order
    list = %w[0.0.0-a.0 0.0.0 1.10.0 2.0.0-alpha.10 2.0.0-beta.9 2.0.0-beta.26
              2.0.0-beta.26.1 2.0.0-beta.26.9 2.0.0-beta.26.10 2.0.0-beta.27 2.0.0-rc.2 2.0.0-rc.10 2.0.0
              2.0.1 2.0.10 2.1.0 2.2.0 2.10.0 10.0.0]
    list.each { |version| refute_nil Subject.order(version), version }
    assert_equal list, list.reverse.sort_by { |version| Subject.order(version) }
  end

  def test_notes_and_version_edges
    check = ->(notes, latest = "0.44.3") { Subject.follow_up_error("asset_pipeline", "0.45.0", latest, notes) }
    exact = "Released next: asset_pipeline 0.45.0"
    [exact, "before\n  #{exact}   \r\nafter", "#{exact}\n"].each { |s| assert_nil check.call(s) }
    %w[0.45.01 10.45.0 0.45.0.1 0.45.0-rc 0.45.0+b a0.45.0 0.45.0x 0x45x0 1.0.45.0].each do |bad|
      assert_equal "notes: missing line\n#{exact}", check.call("Released next: asset_pipeline #{bad}"), bad
    end
    ["", "asset_pipeline 0.45.0", "**Asset Pipeline** v0.45.0.", "ASSET_PIPELINE [0.45.0](url)",
     "Asset Pipeline remains at 0.44.3. Grant 0.45.0 ships tomorrow.",
     "Released next: asset_pipeline 0.33.0\nReleased next: grant 0.45.0",
     "x#{exact}", "#{exact}.", "#{exact}\0", "#{exact}\r", exact.upcase, exact.sub(" ", "  ")].each do |s|
      assert_equal "notes: missing line\n#{exact}", check.call(s), s
    end
    %w[0.45.0 0.45.1].each do |v|
      assert_equal "follows: asset_pipeline 0.45.0 must be newer than #{v}", check.call(@notes, v)
    end
    assert_nil check.call(@notes, "0.45.0-beta.1")
    assert_nil Subject.follow_up_error("amber", "1.2.3", "1.2.2", "Released next: amber 1.2.3")
  end

  def refuse_tag(bad, data)
    @replies[3] = [data]
    reason = "asset_pipeline releases: unsupported tag #{bad}"
    assert_equal expected("STOP — #{reason}", "#{reason}\n#{data}"), invoke(BASE + FOLLOW, 1, "STOP — #{reason}\n#{data}\n")
    assert_equal LOOKUP.take(4), @calls
  end

  def test_unsupported_publications
    @replies.concat(success)
    %w[v0.44.3.1 v0.45 0.44.3 1.0.0 v01.0.0 v0.44.3-0.rc.2 v0.44.3+build v0.044.4 v0.44.03
       v0.45.0-beta.26.0 v0.45.0-beta.26.01 v0.45.0-beta.26.1.1 v0.45.0-beta.26.1x v0.45.0-beta.26x1 v0.45.0-1.26.1
       v0.45.0-beta.26. v0.45.0-beta. v0.45.0-beta v0.45.0- v0.45.0-.26].each do |bad|
      [bad, "v0.44.3"].permutation { |pair| refuse_tag(bad, pages(*pair)) }
    end
    refuse_tag("v2.0.0rc1", pages("v2.0.0", "v2.0.0rc1"))
    data = JSON.parse(pages("v1.0.0rc1", "v2.0.0"))
    data.last << {"draft"=>false, "tag_name"=>"v10.0"}
    refuse_tag("v10.0", JSON.generate(data))
    refuse_tag("v0.45", pages("nightly", "v0.45"))
    refuse_tag("v1.0.2147483648", pages("v2.0.0", "v1.0.2147483648"))
  end

  def test_version_limits
    lookup = @replies.dup
    %w[N.0.0 0.N.0 0.44.N 0.45.0-rc.N 0.45.0-rc.1.N].each do |form|
      low, max, over = %w[2147483646 2147483647 2147483648].map { |n| form.sub("N", n) }
      @notes = "Released next: asset_pipeline #{max}"
      @replies = lookup + [[CONFLICT, 7]] + success(F, G, max)
      @replies[3] = [pages("v#{low}", "v0.0.0")]
      args = BASE + ["--follows", "asset_pipeline=#{max}@#{F}"]
      assert_equal expected("PASS — follows asset_pipeline #{max}", LOCK_ERROR, max, low), invoke(args, 0)
      assert_equal [2, "", USAGE], replay(BASE + ["--follows", "asset_pipeline=#{over}@#{F}"])
      assert_empty @calls
      @replies = lookup + success
      @replies[3] = [pages("v#{max}", "v#{low}")]
      assert_equal expected("PASS — released set", nil, nil, max), invoke(BASE, 0)
      assert_equal "repos/amberframework/asset_pipeline/git/ref/tags/v#{max}", @calls[4].last
      ["v#{max}", "v#{over}"].permutation { |pair| refuse_tag("v#{over}", pages(*pair)) }
    end
  end

  def test_published_prerelease_neighbor
    @replies[3] = [pages("v0.45.0-rc.1", "v0.44.9")]
    @replies.concat([[CONFLICT, 7]] + success(F, G, "0.45.0-rc.2"))
    @notes = "Released next: asset_pipeline 0.45.0-rc.2"
    args = BASE + ["--follows", "asset_pipeline=0.45.0-rc.2@#{F}"]
    assert_equal "# PASS — follows asset_pipeline 0.45.0-rc.2\n", invoke(args, 0).lines.first
    assert_equal "repos/amberframework/asset_pipeline/git/ref/tags/v0.45.0-rc.1", @calls[4].last
  end

  def test_refused_arguments
    invalid = [[], BASE + ["--follows"], BASE.drop(2), BASE.take(2) + BASE.last(2), BASE.take(4), BASE.take(5),
               BASE + %w[--lib grant], BASE + ["extra"], BASE + %w[--report report.md], BASE + BOTH + FOLLOW,
               BASE + FOLLOW + FOLLOW, BASE + ["--follows", "amber=1.0.0@#{A}"], BASE + ["--reports", "out"],
               BASE.take(5) + [""], BASE.take(5) + ["--notes"], BASE.take(5) + ["\xff".b.force_encoding("UTF-8")]]
    BASE.each_slice(2) { |k, v| invalid << BASE + [k, v] }
    ["", "unknown", "AMBER"].each { |s| invalid << BASE.dup.tap { |a| a[1] = s } }
    ["a"*39, "a"*41, "A"*40, "g"*40, A + "\n", ""].each do |sha|
      invalid << BASE.dup.tap { |a| a[3] = sha }
      invalid << BASE + ["--follows", "grant=1.2.3@#{sha}"]
    end
    ["grant", "grant=1.0.0", "grant=0.1@#{G}", "grant=1.0.0-@#{G}", "other=1.0.0@#{G}",
     "grant@1.0.0=#{G}", "grant=1.0.0@#{G}@extra", "grant=1.0.0@#{G}=extra", "grant=1.0.0.1@#{G}"].each do |bad|
      invalid << BASE + ["--follows", bad]
    end
    %W[0.45.0-0.rc.2 0.45.0-rc.01 0.45.0-RC.1 0.45.0-rc1.1 0.45.0-rc 0.45.0-rc.1.0
       0.45.0-beta.26. 0.45.0-beta. 0.45.0- 0.45.0-.26 0.45. 0..0 .45.0 0.45.0+abc 00.45.0 0.045.0 0.45.00 v0.45.0 0x45.0 0.45x0
       0.45.0rc.1 0.45.0xrc.1 0.45.0\n].each do |bad|
      invalid << BASE + ["--follows", "asset_pipeline=#{bad}@#{F}"]
    end
    invalid.each { |args| assert_equal [2, "", USAGE], replay(args), args.inspect }
  end

  SETTINGS = %w[SHARDS_OVERRIDE SHARDS_OPTS SHARDS_INSTALL_PATH CRYSTAL_PATH CRYSTAL_OPTS GH_HOST]
  TOOL = <<~'RUBY'
    require "json"
    home = ENV.fetch("HOME")
    calls = File.join(home, "calls")
    index = File.exist?(calls) ? File.readlines(calls).size : 0
    abort "inherited settings" if (ENV.keys & ENV.fetch("SETTINGS").split).any?
    def pipe(name)
      File.unlink(name) if File.exist?(name)
      File.mkfifo(name)
    end
    pipe("notes") if index.zero? && ENV["SWAP_NOTES"]
    name = File.basename($0)
    name = "uname" if name == "uname-fixture"
    name = "./probe" if name == "probe"
    File.open(calls, "a") { |io| io.puts JSON.generate([name, *ARGV]) }
    output, status, lock = JSON.parse(File.read(File.join(home, "replies"))).fetch(index)
    if ARGV == ["lock"]
      File.open(File.join(home, "saved"), "a") do |io|
        io.puts JSON.generate([Dir.pwd, File.read("shard.yml"), File.read("probe.cr")])
      end
      if ENV["BERYL_REQUIREMENTS"]
        require "yaml"
        requirements = JSON.parse(ENV.fetch("BERYL_REQUIREMENTS"))
        deps = YAML.safe_load(File.read("shard.yml")).fetch("dependencies")
        versions = deps.transform_values { |pin| requirements.fetch(pin.fetch("commit")) }
        if versions.values.uniq.size > 1
          warn "Unable to satisfy the following requirements:"
          versions.sort.each { |lib, version| warn "- `beryl (#{version})` required by `#{lib}`" }
          abort "Failed to resolve dependencies"
        end
        releases = {"amber"=>"2.0.0-beta.26", "grant"=>"0.32.5", "asset_pipeline"=>"0.44.2"}
        shards = {"beryl"=>{"version"=>versions.fetch("amber")}, "mica"=>{"version"=>"0.10.6"}}
        deps.each do |lib, pin|
          shards[lib] = {"version"=>"#{releases.fetch(lib)}+git.commit.#{pin.fetch('commit')}"}
        end
        lock = YAML.dump("shards"=>shards)
      end
      File.write("shard.lock", lock) if lock
      pipe("shard.lock") if ENV["PIPE_LOCK"]
    end
    if ARGV.first == "build"
      File.write("probe", File.read($0))
      File.chmod(0700, "probe")
    end
    (status == 7 ? STDERR : STDOUT).write(output)
    exit(status || 0)
  RUBY

  def external(args, script = "install_set/check_install_set.rb")
    %w[gh minecart crystal-alpha uname-fixture].each do |bin|
      path = File.join(@home, bin)
      File.write(path, "#!#{RbConfig.ruby} --disable-gems\n" + TOOL)
      File.chmod(0700, path)
    end
    # macOS Ruby 2.6 runs uname -m while loading rbconfig.
    uname = File.join(@home, "uname")
    File.write(uname, <<~'SH')
      #!/bin/sh
      if [ "$1" = "-m" ]; then exec /usr/bin/uname "$@"; fi
      exec "$HOME/uname-fixture" "$@"
    SH
    File.chmod(0700, uname)
    FileUtils.mkdir_p(File.join(@home, File.dirname(script)))
    FileUtils.cp(SOURCE, File.join(@home, script))
    File.write(File.join(@home, "replies"), JSON.generate(@replies))
    report, error = %w[report.md stderr].map { |name| File.join(@home, name) }
    pid = Process.spawn(@env, RbConfig.ruby, "--disable-gems", script, *args,
                        chdir: @home, pgroup: true, out: report, err: error, **@process)
    child = Process.detach(pid)
    begin
      assert child.join(5), "checker timed out"
    ensure
      begin
        Process.kill("KILL", -pid)
      rescue Errno::ESRCH
      end
      child.join
    end
    @calls, @saved = %w[calls saved].map do |file|
      path = File.join(@home, file)
      File.exist?(path) ? File.readlines(path).map { |line| JSON.parse(line) } : []
    end
    [child.value.exitstatus, File.read(report), File.read(error)]
  end

  def replay(args)
    @calls, @saved, @limits = [], [], []
    calls, saved, limits, replies = @calls, @saved, @limits, @replies
    fake = Class.new(Subject)
    fake.define_method(:execute) do |argv, dir, seconds|
      output, status, lock = replies.fetch(calls.size)
      calls << argv
      limits << seconds
      if argv == ["minecart", "lock"]
        saved << [dir, File.read("#{dir}/shard.yml"), File.read("#{dir}/probe.cr")]
        File.write(File.join(dir, "shard.lock"), lock) if lock
      elsif lock
        lock.each { |name, text| text ? File.write(File.join(dir, name), text) : File.unlink(File.join(dir, name)) }
      end
      state = {nil=>:pass, 0=>:pass, 7=>:fail, :timeout=>:stop}.fetch(status)
      Subject::Result.new(state, output, status == :timeout ? "timeout after #{seconds}s" : "exit #{status}")
    end
    status = nil
    stdout, stderr = capture_io { Dir.chdir(@home) { status = fake.run(args) } }
    [status, stdout, stderr]
  end

  def invoke(args, code, error = "", real = false)
    File.binwrite(File.join(@home, "notes"), @notes) if @notes
    status, stdout, stderr = real ? external(args) : replay(args)
    assert_equal [code, error], [status, stderr], stdout
    stdout.gsub(/ \d+\.\d{3} \|$/, " TIME |")
  end

  def expected(head, failure = nil, proposed = nil, latest = "0.44.3")
    lines = ["# #{head}", "", "#{Time.now.utc.strftime('%F')} UTC · Candidate amber #{A}", "",
             "## Released", "- amber candidate @ #{A}", "- grant 0.32.6 @ #{G}", "- asset_pipeline #{latest} @ #{P}",
             "- minecart Minecart 14", "- crystal-alpha Crystal 1.22.3", "- uname Darwin 25.1"]
    steps = ["notes", "grant releases", "grant v0.32.6", "grant v0.32.6", "asset_pipeline releases",
             "asset_pipeline v#{latest}", "minecart --version", "crystal-alpha --version", "uname -sr", "released lock"]
    complete = lambda do |set, version|
      lines.concat(["- Locked amber 2.0.0-beta.26.1", "- Locked grant 0.32.6", "- Locked asset_pipeline #{version}",
                    "- Locked beryl 0.2.14", "- Locked mica 0.10.6"])
      ["lock evidence", "install", "installed pins", "build", "run"].each { |step| steps << "#{set} #{step}" }
    end
    failed = failure && failure.split(":").first
    if failure && !proposed
      steps << "released lock evidence"
      steps = steps.take(steps.index(failed) + 1)
      lines = lines.take(4) if steps.size <= 5
    else
      complete.call("released", "0.44.2") unless failure
      if proposed
        lines.concat(["## Proposed", "- amber candidate @ #{A}", "- grant 0.32.6 @ #{G}", "- asset_pipeline #{proposed} @ #{F}"])
        steps << "proposed lock"
        complete.call("proposed", proposed)
      end
    end
    lines.concat(["", "| Step | Result | Seconds |", "| --- | --- | ---: |"])
    steps.each { |s| lines << "| #{s} | #{s == failed ? 'FAIL' : 'OK'} | TIME |" }
    lines.concat(["", "    " + failure.gsub("\n", "\n    ")]) if failure
    lines.join("\n") + "\n"
  end

  def verify_run(kind, real)
    case kind
    when :released
      @replies.concat(success)
      report = invoke(BASE, 0, "", real)
      assert_equal expected("PASS — released set"), report
      assert_equal LOOKUP + BUILD, @calls
    when :named
      @replies.concat(success + success(F))
      report = invoke(BASE + FOLLOW, 0, "", real)
      assert_equal expected("PASS — follows asset_pipeline 0.45.0", nil, "0.45.0"), report
      assert_equal LOOKUP + BUILD + BUILD, @calls
    when :stop
      @replies << [CONFLICT, 7]
      report = invoke(BASE, 1, "STOP — #{LOCK_ERROR}\n", real)
      assert_equal expected("STOP — released lock: exit 7", LOCK_ERROR), report
      assert_equal LOOKUP + BUILD.take(1), @calls
    when :coordinated
      @replies.concat([[CONFLICT, 7]] + success(F))
      @env["SWAP_NOTES"] = "yes" if real
      report = invoke(BASE + FOLLOW, 0, "", real)
      assert File.pipe?(File.join(@home, "notes")) if real
      assert_equal expected("PASS — follows asset_pipeline 0.45.0", LOCK_ERROR, "0.45.0"), report
      assert_equal LOOKUP + BUILD.take(1) + BUILD, @calls
    end
    assert_equal [[manifest, PROBE]] + (%i[named coordinated].include?(kind) ? [[manifest(F), PROBE]] : []), @saved.map { |row| row.drop(1) }
    assert_equal @saved.size, @saved.map(&:first).uniq.size
    @saved.each { |dir,| refute File.exist?(dir) }
    return if real
    build = [180, 300, 600, 10]
    limits = {released: build, named: build + build, stop: [180], coordinated: [180] + build}
    assert_equal [30]*8 + limits.fetch(kind), @limits
  end

  [:released, :named, :stop, :coordinated].each do |kind|
    define_method("test_cli_#{kind}") { verify_run(kind, true) }
    define_method("test_transcript_#{kind}") { verify_run(kind, false) }
  end

  def test_two_follow_ups
    @replies.concat([[CONFLICT, 7]] + success(F, H))
    report = invoke(BASE + BOTH, 0, "")
    assert_equal "# PASS — follows asset_pipeline 0.45.0, grant 0.33.0\n", report.lines.first
    assert_equal [manifest, manifest(F, H)], @saved.map { |s| s[1] }
    assert_equal LOOKUP + [BUILD.first] + BUILD, @calls
    @notes = "Released next: asset_pipeline 0.45.0\nReleased next: grant 0.33.01"
    invoke(BASE + BOTH, 1, "STOP — #{LOCK_ERROR}\nnotes: missing line\nReleased next: grant 0.33.0\n")
    @notes = "Released next: grant 0.45.0\nReleased next: asset_pipeline 0.33.0"
    invoke(BASE + BOTH, 1, "STOP — #{LOCK_ERROR}\nnotes: missing line\nReleased next: asset_pipeline 0.45.0\n" \
                           "notes: missing line\nReleased next: grant 0.33.0\n")
    @notes = "Grant 0.33.0"
    stale = ["--follows", "grant=0.32.6@#{H}"]
    @replies[9][2] = lock(F, H).sub("version: 0.33.0+", "version: 0.32.6+")
    invoke(BASE + FOLLOW + stale, 1, "STOP — #{LOCK_ERROR}\nnotes: missing line\nReleased next: asset_pipeline 0.45.0\nfollows: grant 0.32.6 must be newer than 0.32.6\n")
  end

  # The released set passes in each case, and the named release still decides.
  def test_named_follow_up_decides_beside_a_working_released_set
    list = @replies
    exact = "Released next: asset_pipeline 0.45.0"
    [["", success(F), "notes: missing line\n#{exact}"],
     [exact, [[CONFLICT, 7]], "proposed lock: exit 7\n#{CONFLICT}"],
     [exact, success(F).take(3) + [["late", :timeout]], "proposed run: timeout after 10s\nlate"]].each do |notes, tail, reason|
      @notes = notes
      @replies = list + success + tail
      invoke(BASE + FOLLOW, 1, "STOP — #{reason}\n")
      assert_equal LOOKUP + BUILD + BUILD.take(tail.size), @calls
    end
    @notes = "Released next: asset_pipeline 0.44.3"
    @replies = list + success + success(F, G, "0.44.3")
    invoke(BASE + ["--follows", "asset_pipeline=0.44.3@#{F}"], 1,
           "STOP — follows: asset_pipeline 0.44.3 must be newer than 0.44.3\n")
  end

  # Both named libraries, each with its own version or another one at the same commit.
  def test_named_version_at_its_commit
    list = @replies
    right = lock(F, H)
    [["0.45.0", "0.44.3"], ["0.45.0", "0.45.0-rc.1"], ["0.45.0", "0.45.0.1"], ["0.33.0", "0.32.6"]].each do |version, other|
      lib = version == "0.33.0" ? "grant" : "asset_pipeline"
      @replies = list + [[CONFLICT, 7], ["", 0, right.sub("version: #{version}+", "version: #{other}+")], *success(F, H).drop(1)]
      invoke(BASE + BOTH, 1, "STOP — #{LOCK_ERROR}\nproposed lock evidence: wrong #{lib} version #{other}\n")
      assert_equal LOOKUP + [BUILD.first]*2, @calls
    end
    @replies = list + [[CONFLICT, 7]] + success(F, H)
    assert_equal "# PASS — follows asset_pipeline 0.45.0, grant 0.33.0\n", invoke(BASE + BOTH, 0).lines.first
  end

  def test_cli_refusal
    ["install_set/check_install_set.rb", "Release\\ Tools/check.rb"].each do |printed|
      command = "ruby #{printed}"
      usage = "Usage: #{command} --library amber|grant|asset_pipeline --commit SHA --notes FILE [--follows LIB=VERSION@SHA]... > report.md\n"
      assert_equal [2, "", usage], external(BASE + %w[--report other.md], printed.delete("\\"))
      refute File.exist?(File.join(@home, "other.md"))
      assert_empty @calls
      # The printed words start the same script again.
      output, status = Open3.capture2e("/bin/sh", "-c", command.sub("ruby") { Shellwords.escape(RbConfig.ruby) }, chdir: @home)
      assert_equal [usage, 2], [output, status.exitstatus]
    end
  end

  ISSUE_AMBER = "0ebea9c8314bcfc6a166840e43715888d6c68099"
  ISSUE_GRANT = "5e6e3dbd77194c699ac4da30b0fc57a4cb7dba4b"
  ISSUE_CONFLICT = "3d54ba038ca92ba1a3d1e54f0f0d81e9056457a3"
  ISSUE_WORKING = "2f07f33e36c0e1ac961d7877c18afb3d4b30792e"
  BERYL = {ISSUE_AMBER=>"0.2.10", ISSUE_GRANT=>"0.2.10",
           ISSUE_CONFLICT=>"0.2.14", ISSUE_WORKING=>"0.2.10"}.freeze
  ISSUE_ERROR = <<~TEXT
    STOP — released lock: exit 1
    Unable to satisfy the following requirements:
    - `beryl (0.2.10)` required by `amber`
    - `beryl (0.2.14)` required by `asset_pipeline`
    - `beryl (0.2.10)` required by `grant`
    Failed to resolve dependencies
  TEXT

  def issue_run(commit, status, error)
    @env["BERYL_REQUIREMENTS"] = JSON.generate(BERYL)
    @replies = [[pages("nightly", "v2.0.0-beta.26")], [object("commit", ISSUE_AMBER)],
                [pages("v0.32.5", "v0.32.4")], [object("commit", ISSUE_GRANT)]] + @replies.last(3) +
               [[""], *success.drop(1)]
    args = ["--library", "asset_pipeline", "--commit", commit, "--notes", "notes"]
    report = invoke(args, status, error, true)
    lookup = [["gh", "api", "--paginate", "--slurp", "repos/amberframework/amber/releases?per_page=100"],
              ["gh", "api", "repos/amberframework/amber/git/ref/tags/v2.0.0-beta.26"],
              LOOKUP.first, ["gh", "api", "repos/crimson-knight/grant/git/ref/tags/v0.32.5"]] + LOOKUP.last(3)
    assert_equal lookup + (status.zero? ? BUILD : BUILD.take(1)), @calls
    deps = YAML.safe_load(@saved.fetch(0)[1]).fetch("dependencies")
    assert_equal({"amber"=>ISSUE_AMBER, "grant"=>ISSUE_GRANT, "asset_pipeline"=>commit},
                 deps.transform_values { |pin| pin.fetch("commit") })
    report
  end

  def test_cli_issue_conflict
    report = issue_run(ISSUE_CONFLICT, 1, ISSUE_ERROR)
    assert_equal "# STOP — released lock: exit 1\n", report.lines.first
    assert_equal ISSUE_ERROR.lines.drop(1), report.lines.last(5).map(&:lstrip)
  end

  def test_cli_issue_working
    report = issue_run(ISSUE_WORKING, 0, "")
    assert_equal "# PASS — released set\n", report.lines.first
    assert_includes report, "- Locked beryl 0.2.10\n"
  end

  def test_cli_launch_failure
    @replies.concat(success.take(3) + [["missing runtime", 127]] + success(F))
    invoke(BASE + FOLLOW, 1, "STOP — released run: exit 127\nmissing runtime\n", true)
    assert_equal LOOKUP + BUILD, @calls
  end

  def test_other_candidates
    amber = [["gh", "api", "--paginate", "--slurp", "repos/amberframework/amber/releases?per_page=100"],
             ["gh", "api", "repos/amberframework/amber/git/ref/tags/v2.0.0-beta.27"]]
    data = JSON.parse(pages("v2.0.0-beta.26", "v2.0.0-beta.27"))
    %w[v1.99.99 v1.0.0rc1 v1.0.0rc2 nightly vNext 1.99 v1.0.0.1].each { |tag| data.last << {"draft"=>false, "tag_name"=>tag} }
    data.first << {"draft"=>true, "tag_name"=>"v3.0"}
    list = @replies
    [["grant", G, 3, 2], ["asset_pipeline", P, 0, 3]].each do |lib, sha, index, size|
      @replies = [[JSON.generate(data)], [object("commit", A)]] +
                 list.slice(index, size) + list.last(3) + success
      report = invoke(["--library", lib, "--commit", sha, "--notes", "notes"], 0)
      assert_equal "# PASS — released set\n", report.lines.first
      assert_equal amber + LOOKUP.slice(index, size) + LOOKUP.last(3) + BUILD, @calls
      assert_equal YAML.safe_load(manifest), YAML.safe_load(@saved.last[1])
    end
  end

  def test_unreadable_github_and_tools
    list = @replies
    [[0, "", "invalid JSON"], [0, "{", "invalid JSON"], [0, "{}", "invalid pages"],
     [0, "[[],{}]", "invalid pages"], [0, "[[42]]", "invalid release"], [0, "[[[]]]", "invalid release"],
     [0, '[[{"tag_name":"0.1.2"}]]', "invalid release"],
     [0, '[[{"draft":false}]]', "invalid tag"], [0, '[[{"draft":false,"tag_name":""}]]', "invalid tag"],
     [0, "[]", "no published version"], [0, "[[]]", "no published version"],
     [0, '[[{"draft":true}]]', "no published version"], [0, pages("nightly", "dev"), "no published version"],
     [1, "[]", "invalid tag object"], [1, "{}", "invalid tag object"], [1, object("tree", A), "invalid tag object"],
     [1, object("commit", 42), "invalid tag SHA"], [1, object("commit", "a"*39), "invalid tag SHA"],
     [2, object("tag", T), "tag cycle"], [5, "", "empty version"], [4, "down", "exit 7", 7]].each do |i, data, error, status|
      @replies = list.dup
      @replies[i] = [data, status]
      label = {0=>"grant releases", 1=>"grant v0.32.6", 2=>"grant v0.32.6", 4=>"asset_pipeline v0.44.3", 5=>"minecart --version"}.fetch(i)
      invoke(BASE + FOLLOW, 1, "STOP — #{label}: #{error}\n" + (data.empty? ? "" : "#{data}\n"))
      assert_equal LOOKUP.take(i+1), @calls
    end
  end

  def test_input_errors
    @notes = nil
    invoke(BASE, 1, "STOP — notes: expected a regular file\n")
    assert_empty @calls
    @notes = "\xff".b
    invoke(BASE, 1, "STOP — notes: invalid UTF-8\n")
    assert_empty @calls
    checker = Subject.new("amber", A, {})
    path = File.join(@home, "notes")
    File.write(path, "original")
    open_file = File.method(:open)
    swap = lambda do |name, mode, &read|
      assert_equal File::RDONLY | File::NONBLOCK, mode
      open_file.call(name, mode) do |io|
        File.unlink(name)
        Dir.mkdir(name)
        read.call(io)
      end
    end
    File.stub(:open, swap) { assert_equal "original", checker.read_file(path) }
    checker.stub(:puts, ->(*) { raise IOError, "write failed" }) do
      assert_equal ["", "STOP — report: write failed\n"], capture_io { assert_equal 1, checker.check(@home) }
    end
  end

  # A real file at its size limit: the whole report fits, or its last byte does not.
  {fits: [0, 0, ""], cut: [1, 1, "STOP — report: File too large"]}.each do |name, (missing, status, reason)|
    define_method("test_cli_report_#{name}") do
      before = trap("XFSZ", "IGNORE")
      File.write(File.join(@home, "notes"), @notes)
      @replies.concat([["x" * 9_000, 7]] + success(F))
      size = replay(BASE + FOLLOW)[1].bytesize
      @process = {rlimit_fsize: size - missing}
      code, report, error = external(BASE + FOLLOW)
      assert_equal [status, size - missing, reason], [code, report.bytesize, error[/\A.*?(?= @|\n|\z)/]]
      assert_equal "# PASS — follows asset_pipeline 0.45.0\n", report.lines.first
    ensure
      trap("XFSZ", before || "DEFAULT")
    end
  end

  def test_cli_notes_pipe
    @notes = nil
    File.mkfifo(File.join(@home, "notes"))
    reason = "notes: expected a regular file"
    assert_equal expected("STOP — #{reason}", reason), invoke(BASE, 1, "STOP — #{reason}\n", true)
    assert_empty @calls
  end

  [nil, :replace].each do |swap|
    define_method("test_cli_lock_pipe_#{swap || :initial}") do
      @env["PIPE_LOCK"] = "yes"
      @replies << ["", 0, swap && lock]
      reason = "released lock evidence: expected a regular file"
      assert_equal expected("STOP — #{reason}", reason), invoke(BASE + FOLLOW, 1, "STOP — #{reason}\n", true)
      assert_equal LOOKUP + [BUILD.first], @calls
    end
  end

  def test_lock_versions
    @replies.concat(success)
    @replies[8][2] = lock.sub("2.0.0-beta.26.1", "1.0.0rc1").sub("0.32.6", "0.32").sub("0.44.2", "0.44.2.1")
    report = invoke(BASE, 0)
    assert_includes report, "- Locked amber 1.0.0rc1\n- Locked grant 0.32\n- Locked asset_pipeline 0.44.2.1\n"
  end

  def test_lock_evidence
    list = @replies
    [[nil, "expected a regular file"], [lock.sub(A, A + "0"), "wrong amber commit"],
     [lock.sub("+git.commit.#{A}", ""), "wrong amber commit"],
     [lock.sub("2.0.0-beta.26.1", ""), "missing amber version"],
     ["{}", "invalid lock"], ["[]", "invalid lock"], [lock.sub(A, H), "wrong amber commit"],
     [lock.sub(G, H), "wrong grant commit"], [lock.sub(P, H), "wrong asset_pipeline commit"],
     [lock.sub("mica:", "other:"), "missing mica version"], [lock.sub("0.2.14", "bad"), "missing beryl version"],
     [lock.sub("0.10.6", "123"), "missing mica version"]].each do |data, reason|
      @replies = list + [["", 0, data]] + success.drop(1)
      invoke(BASE + FOLLOW, 1, "STOP — released lock evidence: #{reason}\n")
      assert_equal LOOKUP + [BUILD.first], @calls
    end
  end

  def test_pins_replaced_during_install
    list = @replies
    released, proposed = [P, F].map do |sha|
      yml, text = manifest(sha), lock(sha)
      [{"shard.yml"=>yml.sub(sha, H)}, {"shard.lock"=>text.sub(sha, H)},
       {"shard.yml"=>yml.sub(sha, H), "shard.lock"=>text.sub(sha, H)}, {"shard.lock"=>text + "\n"}]
    end
    cases = released.map { |files| [files, "verified pins changed"] }
    cases << [{"shard.lock"=>nil}, "expected a regular file"]
    cases.each do |files, reason|
      @replies = list + [["", 0, lock], ["", 0, files]] + success.drop(2)
      invoke(BASE + FOLLOW, 1, "STOP — released installed pins: #{reason}\n")
      assert_equal LOOKUP + BUILD.take(2), @calls
    end
    proposed.each do |files|
      @replies = list + [[CONFLICT, 7], ["", 0, lock(F)], ["", 0, files]] + success.drop(2)
      invoke(BASE + FOLLOW, 1, "STOP — #{LOCK_ERROR}\nproposed installed pins: verified pins changed\n")
      assert_equal LOOKUP + [BUILD.first] + BUILD.take(2), @calls
    end
  end

  def test_failures_and_deadlines
    list = @replies
    %w[lock install build run].zip([180, 300, 600, 10]).each_with_index do |(step, limit), i|
      @replies = list + success.take(i) + [["late", :timeout]]
      invoke(BASE + FOLLOW, 1, "STOP — released #{step}: timeout after #{limit}s\nlate\n")
      assert_equal LOOKUP + BUILD.take(i+1), @calls
      @replies = list + success.take(i) + [["failed", 7]] + success(F).take(i) + [["again", 7]]
      invoke(BASE + FOLLOW, 1, "STOP — released #{step}: exit 7\nfailed\nproposed #{step}: exit 7\nagain\n")
      assert_equal LOOKUP + BUILD.take(i+1)*2, @calls
    end
    ["", "Install set OK", "Install set OK\nmore\n"].each do |text|
      @replies = list + success.take(3) + [[text]]
      invoke(BASE, 1, "STOP — released run: unexpected output\n" + (text.empty? ? "" : "#{text.chomp}\n"))
    end
  end

  def test_diagnostic_tail
    list = @replies
    [19, 20, 21].each do |count|
      lines = (1..count).map(&:to_s)
      @replies = list + [[lines.join("\n") + "\n", 7]]
      invoke(BASE, 1, "STOP — released lock: exit 7\n#{lines.last(20).join("\n")}\n")
    end
  end

  def test_runner
    checker = Subject.new("grant", G, {})
    run = ->(code) { checker.execute(["/bin/sh", "-c", code], @home, 1) }
    kill = Process.method(:kill)
    Process.stub(:kill, ->(sig, group) { assert_operator group, :<, 0; kill.call(sig, group) }) do
      assert_equal Subject::Result.new(:pass, "ok\n", nil, ""), run.call("echo ok")
    end
    assert_equal Subject::Result.new(:fail, "", "exit 7", "error\n"), run.call("echo error >&2; exit 7")
    assert_equal Subject::Result.new(:pass, "", nil, "Install set OK\n"), run.call("echo Install set OK >&2")
    original = ENV.to_h
    begin
      SETTINGS.each { |name| ENV[name] = "set" }
      code = SETTINGS.map { |name| "test -z \"${#{name}+x}\"" }.join(" && ")
      assert_equal :pass, run.call(code).state
      assert_equal ["set"] * SETTINGS.size, ENV.values_at(*SETTINGS)
    ensure
      ENV.replace(original)
    end
    assert_equal Subject::Result.new(:stop, "", "exit signal 15", ""), run.call("kill -TERM $$")
    {125=>:fail, 126=>:stop, 127=>:stop, 128=>:fail}.each do |code, state|
      assert_equal Subject::Result.new(state, "", "exit #{code}", ""), run.call("exit #{code}")
    end
    error = assert_raises(Subject::Stop) { checker.step("missing", ["./not-installed"], @home) }
    assert_equal "missing: No such file or directory - ./not-installed", checker.instance_variable_get(:@failures).last
    assert_equal Subject::Stop.to_s, error.message
  end

  def test_process_group_cleanup
    checker = Subject.new("grant", G, {})
    child = "(sleep 0.5; echo leaked > leaked) & echo started"
    before = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    timeout = checker.execute(["/bin/sh", "-c", "echo $$ > pid; " + child + "; sleep 3"], @home, 0.2)
    assert_equal Subject::Result.new(:stop, "started\n", "timeout after 0.2s", ""), timeout
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - before
    assert_operator elapsed, :>=, 0.19
    assert_operator elapsed, :<, 2
    pid = Integer(File.read(File.join(@home, "pid")))
    assert_raises(Errno::ECHILD) { Process.waitpid(pid, Process::WNOHANG) }
    assert_equal Subject::Result.new(:pass, "started\n", nil, ""), checker.execute(["/bin/sh", "-c", child], @home, 1)
    sleep 0.65
    refute File.exist?(File.join(@home, "leaked"))
  end
end
