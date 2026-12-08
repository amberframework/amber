#!/usr/bin/ruby
# Round 28, card AC11: co-op players per $4 droplet, WebSockets over HTTP/1.1 against HTTP/2.
#
#   /usr/bin/ruby ac11_game.rb dry-run cells/AC11.json KIT_REPO [--alongside ID,...]   # print the whole plan; creates nothing
#   /usr/bin/ruby ac11_game.rb session cells/AC11.json KIT_REPO [--alongside ID,...]   # create, build, run, fetch, destroy
#   /usr/bin/ruby ac11_game.rb cleanup [SESSION_ID]                 # as round28.rb cleanup
#   /usr/bin/ruby ac11_game.rb check_apt_pins [--update]            # every apt pin against Ubuntu's signed indexes (check_apt_pins.rb)
#
# AC5's session (ac5_game.rb: droplets tagged amber-capacity with the expiry in their names, the
# refusal to start while a tagged droplet or VPC exists, one build of the kit's relay and relay_load
# shared by every machine and checked by sha256, the relay's production YAML with the caps lifted,
# the doctl proof and cost record written in the ensure step) with remote/run_ac11_cells.rb on each
# pair: every transport cell of the cells file (h1, WebSockets over HTTP/1.1 + TLS 1.3; h2,
# WebSockets over HTTP/2 extended CONNECT + TLS 1.3) runs its ramp and hold on the same pair, in an
# order that rotates by one cell per pair, so each transport goes first on every other pair.
#
# Collector sessions (cells/AC11-gc-*.json): kit_builds names two kit commits (before and after),
# each built into its own relay with the Amber its shard.lock pins, and each cell names its "kit";
# fixed_games, fixed_steps and fixed_repeats replace the ramp and holds with fixed counts on a
# fresh relay per phase (remote/run_ac11_cells.rb); collector_record compiles the relays through
# relay_entry (the kit's relay_with_collector_record.cr) and saves each phase's collector.jsonl.
require_relative "ac5_game"
require_relative "remote/ac11_measures"
require "tempfile"

# The keys AC11 adds to AC5's remote config for pair PAIR.
def ac11_run_config(plan, pair)
  config = {"transport_cells" => Ac11Measures.transport_order(plan.fetch("transport_cells"), pair),
            "relay_gc_stats" => plan.fetch("relay_gc_stats", true),
            "require_generator_transport_report" => plan.fetch("require_generator_transport_report", true)}
  %w[fixed_games fixed_steps fixed_step_seconds fixed_warmup_seconds fixed_repeats collector_record
     loadgen_steal_limit disturbed_repeats equal_load_games equal_load_steps equal_load_step_seconds equal_load_warmup_seconds
     pair_deadline_seconds].each do |key|
    config[key] = plan[key] if plan.key?(key)
  end
  config
end

# Whether the cells file's kit commit is on the kit's KIT_BRANCH (the plan's "kit_commit_on_branch",
# e.g. "main"): the final session measures merged kit code only. Checked against the kit checkout's
# origin/<branch>, so fetch it first. True when the plan names no branch.
def kit_commit_on_branch?(plan, kit_repo)
  branch = plan["kit_commit_on_branch"] or return true
  commit = run!("git", "-C", kit_repo, "rev-parse", plan.fetch("kit_commit")).strip
  system("git", "-C", kit_repo, "merge-base", "--is-ancestor", commit, "origin/#{branch}", err: File::NULL)
end

def check_transport_cells!(plan)
  list_of_cells = plan.fetch("transport_cells")
  abort "transport_cells is empty" if list_of_cells.empty?
  list_of_cells.each do |cell|
    abort "transport cell #{cell.inspect}: transport must be one of #{Ac11Measures::TRANSPORTS.join(", ")}" unless Ac11Measures::TRANSPORTS.include?(cell["transport"])
    abort "transport cell #{cell.inspect}: label must be a plain folder name" unless cell["label"].to_s.match?(/\A[a-z0-9][a-z0-9_-]*\z/)
  end
  labels = list_of_cells.map { |cell| cell["label"] }
  abort "transport cell labels repeat: #{labels.join(", ")}" unless labels.uniq.size == labels.size
  if (list_of_builds = plan["kit_builds"])
    kits = list_of_builds.map { |build| build["label"] }
    list_of_cells.each { |cell| abort "transport cell #{cell["label"]}: kit must be one of #{kits.join(", ")}" unless kits.include?(cell["kit"]) }
  end
  limit = plan.fetch("loadgen_steal_limit", Ac11Measures::LOADGEN_STEAL_LIMIT)
  abort "loadgen_steal_limit must be a share between 0 and 0.05" unless limit.is_a?(Numeric) && limit.positive? && limit <= 0.05
  repeats = plan.fetch("disturbed_repeats", 2)
  abort "disturbed_repeats must be an integer from 0 to 5" unless repeats.is_a?(Integer) && repeats.between?(0, 5)
  if plan["equal_load_games"]
    %w[equal_load_games equal_load_steps equal_load_step_seconds equal_load_warmup_seconds].each { |key| abort "equal_load_games needs #{key}" unless plan[key].is_a?(Integer) && plan[key] > 0 }
    abort "the equal-load phase must measure at least 300 s" if plan["equal_load_steps"] * plan["equal_load_step_seconds"] < 300
  end
  if plan["fixed_games"]
    %w[fixed_steps fixed_step_seconds fixed_warmup_seconds].each { |key| abort "fixed_games needs #{key}" unless plan[key].is_a?(Integer) && plan[key] > 0 }
  end
end

# Everything a session would do, from the same functions the session uses, with placeholder
# addresses; reads DigitalOcean (droplets, VPCs, prices) and changes nothing.
def ac11_dry_run(cells_path, kit_repo, alongside = [])
  plan = JSON.parse(File.read(cells_path))
  refuse_unfilled_values!(cells_path, plan)
  check_transport_cells!(plan)
  kit_repo = File.expand_path(kit_repo)
  card = plan.fetch("card")
  puts "== AC11 dry run of #{cells_path} (#{Time.now.utc.iso8601}); nothing is created"
  kit_commit = run!("git", "-C", kit_repo, "rev-parse", plan.fetch("kit_commit")).strip
  amber_for_relay = relay_amber_commit(kit_repo, kit_commit)
  harness_commit = run!("git", "-C", REPO, "rev-parse", "HEAD").strip
  has_relay_amber = system("git", "-C", REPO, "cat-file", "-e", "#{amber_for_relay}^{commit}", err: File::NULL)
  kit_help = run!("git", "-C", kit_repo, "show", "#{kit_commit}:tooling/relay_load/relay_load_main.cr")
  puts "harness commit: #{harness_commit}"
  puts "kit: amberframework/amber_game_kit #{kit_commit}; relay_load --transport at this commit: #{kit_help.include?("--transport") ? "yes" : "NO (the h2 cell will record \"transport unavailable\")"}"
  if plan["kit_commit_on_branch"]
    puts "kit commit on origin/#{plan["kit_commit_on_branch"]}: #{kit_commit_on_branch?(plan, kit_repo) ? "yes" : "NO (the session refuses: set kit_commit to the merge commit)"}"
  end
  puts "relay's Amber (shard.lock): #{amber_for_relay} #{has_relay_amber ? "(in this repository)" : "(MISSING here: the session refuses; git fetch it)"}"
  list_of_builds = plan["kit_builds"] ? list_of_kit_builds(plan, kit_repo) : []
  list_of_builds.each do |build|
    present = system("git", "-C", REPO, "cat-file", "-e", "#{build["relay_amber_commit"]}^{commit}", err: File::NULL)
    missing = plan.fetch("relay_entry_files", []).reject { |path| system("git", "-C", kit_repo, "cat-file", "-e", "#{build["kit_commit"]}:#{path}", err: File::NULL) }
    puts "kit build #{build["label"]}: kit #{build["kit_commit"]}, Amber #{build["relay_amber_commit"]} #{present ? "(in this repository)" : "(MISSING here: the session refuses)"}; " \
         "#{build["relay_binary"]} from #{plan.fetch("relay_entry", "src/relay.cr")}#{missing.empty? ? "" : ", copying #{missing.join(", ")} from #{plan["relay_entry_files_from"]}"}" \
         "#{build["builds_generator"] ? "; relay_load from this tree" : ""}; compiler #{build["compiler"]} on #{build["builder"]}"
  end
  if has_relay_amber
    files = shard_files({}, amber_for_relay)
    development = files["shard.yml"][/^development_dependencies:\n((?:  .*\n|\n)*)/, 1].to_s.scan(/^  ([\w-]+):/).flatten
    runtime = files["shard.lock"].to_s.scan(/^  ([\w-]+):\n((?:    .*\n)*)/).reject { |name, _| development.include?(name) }
                                  .map { |name, body| "#{name} #{body[/^    version: (\S+)/, 1]}" }
    puts "Amber's runtime shards for the relay build (minecart install --frozen, sha256 #{LOCK.dig("local_tools", "minecart", "sha256")[0, 12]}...): #{runtime.empty? ? "none" : runtime.join(", ")}"
  end
  begin
    puts "minecart (tools.lock.json local_tools, checked before droplets): #{verified_minecart} matches its pin"
  rescue => e
    puts "minecart: #{e.message}  <- the session refuses before creating droplets"
  end
  puts "compiler #{plan["compiler"]}: #{LOCK.dig("compilers", plan["compiler"], "homebrew", "compiler_version") || LOCK.dig("compilers", plan["compiler"], "download")}"
  puts "relay flags: #{plan["relay_build_flags"].join(" ")}; generator flags: #{plan["generator_build_flags"].join(" ")}"
  builder_roles(plan).each do |compiler, role|
    puts "compilers-#{role}.tsv on builder #{role} (setup_loadgen.sh installs only these): #{compilers_tsv([compiler]).strip.tr("\t", " ")}"
  end
  relay_binaries = list_of_builds.empty? ? ["game_relay"] : list_of_builds.map { |build| build["relay_binary"] }
  puts "builds (remote/build_game.sh, in sample_game/relay): #{plan.fetch("relay_entry", "src/relay.cr")} -> #{relay_binaries.map { |name| "bin/#{name}" }.join(", ")}; " \
       "lib/amber_game_kit/tooling/relay_load/relay_load_main.cr -> bin/relay_load"
  quiet_timers = File.read(File.join(HARNESS, "remote", "quiet_timers.sh"))
  puts "targets (remote/setup_target.sh -> quiet_timers.sh before/after): every systemd timer on the image stopped and masked, " \
       "and #{quiet_timers[/^NAMED_SERVICES="(.*)"/, 1]}; before and after lists in session/setup-p<k>-target.log; setup fails if a timer is still scheduled"
  if (gate = host_class_gate(plan))
    low, high = host_class_range(gate)
    puts "target host class gate (host_class_gate.rb): after each target boots and before setup, lscpu's BogoMIPS must be #{gate["bogomips"]} ± #{(gate["tolerance"] * 100).round(2)}% " \
         "(#{low.round(2)} to #{high.round(2)}); otherwise the target is destroyed and recreated in the session VPC, at most #{gate["max_attempts"]} droplets per target, " \
         "then the session fails and destroys every droplet; load generators are read and recorded, not gated; every attempt in session/host-class-attempts.json and session.json host_class_attempts"
  else
    puts "target host class gate: OFF (no target_host_class in the cells file); targets are recorded in pairs/pair<k>/target-host.txt only"
  end
  puts "ensure step, before destruction: each target's journalctl -b and dmesg saved gzip-compressed to target-journals/p<k>-target.{journal,dmesg}.txt.gz (300 s bound)"

  puts "\n== preflight (the session aborts on any of these)"
  puts "apt pins: the session checks all #{LOCK.fetch("apt").values.sum(&:size)} against Ubuntu's signed indexes first; check now with ac11_game.rb check_apt_pins"
  begin
    # The same rule as preflight!: droplets and VPCs of the --alongside sessions are left alone.
    allowed_tags = alongside.map { |id| "#{TAG}-#{id}" }
    tagged = doctl_json("compute", "droplet", "list", "--tag-name", TAG)
    left, others = tagged.partition { |droplet| (droplet["tags"] & allowed_tags).empty? }
    puts "--alongside sessions (left untouched): #{alongside.empty? ? "none" : alongside.join(", ")}; their droplets: #{others.size}"
    puts "droplets tagged #{TAG} outside them: #{left.empty? ? "none" : left.map { |droplet| droplet["name"] }.join(", ") + "  <- the session would refuse"}"
    vpcs = doctl_json("vpcs", "list").select { |vpc| vpc["name"].start_with?("#{TAG}-") }
                                     .reject { |vpc| alongside.include?(vpc["name"].sub("#{TAG}-", "")) }
    puts "VPCs named #{TAG}-* outside them: #{vpcs.empty? ? "none" : vpcs.map { |vpc| vpc["name"] }.join(", ") + "  <- the session would refuse"}"
  rescue => e
    puts "doctl not reachable (#{e.message.lines.first&.strip}); the session's preflight would fail"
  end
  status = run!("git", "-C", REPO, "status", "--porcelain", "--", "src", "benchmarks/schema_contract_http_server.cr", "benchmarks/digitalocean/round28/harness")
  puts "harness tree: #{status.strip.empty? ? "clean" : "UNCOMMITTED changes, the session would refuse:\n#{status}"}"
  kit_status = run!("git", "-C", kit_repo, "status", "--porcelain", "--", "tooling/relay_load", "src", "sample_game/relay")
  puts "kit tree: #{kit_status.strip.empty? ? "clean" : "UNCOMMITTED changes, the session would refuse:\n#{kit_status}"}"

  started = Time.now.utc
  session_id = "#{plan.fetch("session_prefix", card.downcase)}-#{started.strftime("%Y%m%d%H%M")}"
  expiry = (started + MAX_DROPLET_HOURS * 3600).strftime("%Y%m%d%H%M")
  pairs = (1..plan.fetch("pairs")).to_a
  puts "\n== droplets (session #{session_id}, region #{plan["region"]}, tags #{TAG} and #{TAG}-#{session_id}, one new VPC #{TAG}-#{session_id})"
  pairs.each do |pair|
    puts "#{TAG}-#{session_id}-p#{pair}-target-exp#{expiry}  #{plan["target_size"]}"
    puts "#{TAG}-#{session_id}-p#{pair}-loadgen-exp#{expiry}  #{plan["loadgen_size"]}"
  end
  list_of_prices = begin
    prices([plan["target_size"], plan["loadgen_size"]].uniq)
  rescue => e
    puts "prices: doctl not reachable (#{e.message.lines.first&.strip})"
    {}
  end

  config_for = ->(pair) do
    game_run_config(plan, pair, target_private: "<p#{pair}-target-private>", target_interface: "eth1", loadgen_interface: "eth1",
                    environment: {"card" => card, "session_id" => session_id, "pair" => pair}).merge(ac11_run_config(plan, pair))
      .merge(list_of_builds.empty? ? {} : {"relay_builds" => list_of_builds.to_h { |build| [build["label"], {"binary" => "/opt/amber-bench/bin/#{build["relay_binary"]}", "home" => build["relay_home"]}] }})
  end
  puts "\n== time and cost"
  if plan["fixed_games"]
    phases = Ac11Measures.fixed_phase_count(config_for.(1))
    pair_seconds = phases * Ac11Measures.fixed_phase_seconds(config_for.(1))
    puts "collector session: #{phases} phases of about #{(Ac11Measures.fixed_phase_seconds(config_for.(1)) / 60.0).round(1)} min per pair (pairs run in parallel): #{(pair_seconds / 60.0).round(1)} min"
  else
    cell_seconds = Ac11Measures.worst_case_seconds(config_for.(1))
    pair_seconds = cell_seconds * plan["transport_cells"].size
    puts "worst case per transport cell: #{(cell_seconds / 60.0).round(1)} min; per pair (#{plan["transport_cells"].size} cells, pairs run in parallel): #{(pair_seconds / 60.0).round(1)} min"
  end
  puts "pair deadline: #{plan["pair_deadline_seconds"]} s (#{(plan["pair_deadline_seconds"] / 60.0).round(1)} min)#{pair_seconds > plan["pair_deadline_seconds"] ? "  <- shorter than the worst case: phases that would pass it are skipped and their counts recorded as undecided" : ""}"
  setup_hours = 0.45
  expected_hours = setup_hours + [pair_seconds, plan["pair_deadline_seconds"]].min / 3600.0
  puts "droplet lifetime: worst case about #{expected_hours.round(2)} h (about #{(setup_hours * 60).round} min setup and build), at most #{MAX_DROPLET_HOURS} h by the expiry names" \
       "#{setup_hours + plan["pair_deadline_seconds"] / 3600.0 > MAX_DROPLET_HOURS ? "  <- the pair deadline plus setup passes the expiry" : ""}"
  unless list_of_prices.empty?
    hourly = pairs.sum { |_| list_of_prices.dig(plan["target_size"], "hourly_usd").to_f + list_of_prices.dig(plan["loadgen_size"], "hourly_usd").to_f }
    list_of_prices.each { |slug, price| puts "price #{slug}: $#{price["hourly_usd"]}/h ($#{price["monthly_usd"]}/month)" }
    puts "estimated cost: $#{(hourly * expected_hours).round(2)} worst case, $#{(hourly * MAX_DROPLET_HOURS).round(2)} if every droplet lived to its expiry"
    if (gate = host_class_gate(plan))
      # A replaced target costs its own few minutes, and the build starts only when every machine is
      # set up, so churn past the load generators' setup holds every droplet (counted in full here).
      churn_minutes = HOST_CLASS_MINUTES_PER_ATTEMPT * (gate["max_attempts"] - 1)
      target_rate = list_of_prices.dig(plan["target_size"], "hourly_usd").to_f
      rejected = pairs.size * (gate["max_attempts"] - 1) * target_rate * HOST_CLASS_MINUTES_PER_ATTEMPT / 60.0
      no_match = hourly * gate["max_attempts"] * HOST_CLASS_MINUTES_PER_ATTEMPT / 60.0 + rejected
      puts "host class churn: about #{HOST_CLASS_MINUTES_PER_ATTEMPT} min per target attempt (create, boot, read, delete). Worst case #{gate["max_attempts"] - 1} replacements: " \
           "#{churn_minutes} min more for all #{pairs.size * 2} droplets ($#{(hourly * churn_minutes / 60.0).round(2)}) plus the rejected targets ($#{rejected.round(3)}); " \
           "a session that finds no match fails after about #{gate["max_attempts"] * HOST_CLASS_MINUTES_PER_ATTEMPT} min, about $#{no_match.round(2)}"
    end
  end

  base_settings = kit_production_settings(kit_repo, kit_commit)
  puts "\n== relay settings (config/environments/production.yml on each target; the kit's production YAML with AC5's caps lifted)"
  puts relay_settings(base_settings, "<target-private>").to_yaml

  puts "== per pair (remote/run_ac11_cells.rb --plan-only on each pair's config)"
  pairs.each do |pair|
    Tempfile.create(["ac11-pair#{pair}", ".json"]) do |file|
      file.write(JSON.pretty_generate(config_for.(pair)))
      file.flush
      print run!("/usr/bin/ruby", File.join(HARNESS, "remote", "run_ac11_cells.rb"), file.path, "--plan-only")
    end
  end
  puts "\n== after the pairs"
  puts "results fetched to #{File.join(ROUND28, card, session_id)}/pair<k>/<cell>/<phase>; session/session.json records droplets, hours and estimated cost"
  puts "ensure step: doctl compute droplet delete --tag-name #{TAG}-#{session_id}; VPC deleted; cleanup/doctl-after.txt lists --tag-name #{TAG}-#{session_id} and --tag-name #{TAG}"
  puts "then: /usr/bin/ruby combine_ac11.rb ../AC11 ../AC11/#{session_id} [more sessions]"
end

if __FILE__ == $PROGRAM_NAME
  case ARGV.shift
  when "dry-run"
    alongside_index = ARGV.index("--alongside")
    ac11_dry_run(ARGV.fetch(0), ARGV.fetch(1), alongside_index ? ARGV.fetch(alongside_index + 1).split(",") : [])
  when "session"
    cells_path = ARGV.fetch(0)
    session_plan = JSON.parse(File.read(cells_path))
    refuse_unfilled_values!(cells_path, session_plan)
    check_transport_cells!(session_plan)
    abort "refusing to start: kit_commit is not on the kit's origin/#{session_plan["kit_commit_on_branch"]} (git fetch the kit, or set the merge commit)" unless kit_commit_on_branch?(session_plan, File.expand_path(ARGV.fetch(1)))
    # minecart runs only after the droplets are built (install_shards); check its pin before any exist.
    begin
      verified_minecart
    rescue => e
      abort "refusing to start: #{e.message}"
    end
    alongside_index = ARGV.index("--alongside")
    ac5_session(cells_path, ARGV.fetch(1), alongside_index ? ARGV.fetch(alongside_index + 1).split(",") : [],
                runner: "run_ac11_cells.rb") { |plan, pair| ac11_run_config(plan, pair) }
  when "check_apt_pins" then exec("/usr/bin/ruby", File.join(HARNESS, "check_apt_pins.rb"), *ARGV)
  when "cleanup"
    $scope = ARGV[0]
    destroy_everything(nil)
  else abort File.read(__FILE__).lines[1, 6].join
  end
end
