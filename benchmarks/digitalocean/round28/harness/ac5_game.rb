#!/usr/bin/ruby
# Round 28, card AC5: co-op game players on one $4 droplet (PLAN section 7, "AC5").
#
#   /usr/bin/ruby ac5_game.rb session cells/AC5.json KIT_REPO [--alongside ID,...]   # create, build, run, fetch, destroy
#   /usr/bin/ruby ac5_game.rb cleanup [SESSION_ID]              # as round28.rb cleanup
#
# The game kit's sample relay (amberframework/amber_game_kit, an Amber V2 app over the kit's
# relay base) runs on each pair's s-1vcpu-512mb-10gb target with its production settings and
# TLS 1.3 on Beryl through its tls_listener, the way the live games serve phones. The kit's
# relay_load generator on the pair's load generator opens rooms of 4 phones over wss:// that
# send compact positions at the kit's rate (6 a second, web/kit/peer_motion.js) and host world
# snapshots (2.61 a second, the generator's measured default), every message through the relay
# (no direct links: the relay's worst case). remote/run_game_cells.rb ramps the rooms and then
# holds the largest count that passed for 10 minutes; see its header.
#
# Caps lifted, as the kit's own run_capacity.rb lifts them: every phone comes from one address,
# so the per-network and per-visitor limits would turn the ramp away long before the relay
# strains, and the game cap (max_active_games, 60 by default) is what this card sizes. Every
# other setting is the kit's sample_game/relay/config/environments/production.yml at the commit.
#
# Machines, tags, expiry names, pinned tools, the D-new compiler install, iperf3/ping, and the
# ensure-step cleanup with its doctl proof are round28.rb's (required below).
require_relative "round28"
require_relative "host_class_gate"
require "yaml"
require "securerandom"

RELAY_PORT = 8443
PLAIN_RELAY_PORT = 4232
LIFTED = 1_000_000
# server.max_connections (Amber v2-dev from #1540; amber_game_kit#23 ships 2,000) is set out of reach
# wherever the kit's YAML sets it: production's connection limit and its reaper stay on the code
# path but never bind, and its 90% pressure point (90,000) never arrives. 100,000 plus Amber's 256
# spare descriptors fits under the relay unit's LimitNOFILE=200000, so Amber keeps it as written.
# A YAML without the key (AC5's relay, whose Amber predates the setting) is left exactly as it was.
SERVER_MAX_CONNECTIONS = 100_000

def kit_production_settings(kit_repo, kit_commit)
  YAML.safe_load(run!("git", "-C", kit_repo, "show", "#{kit_commit}:sample_game/relay/config/environments/production.yml")) || {}
end

# The kit's production settings with the caps lifted (server.max_connections too, where the YAML
# sets it) and the TLS listener on TARGET_PRIVATE.
def relay_settings(base, target_private)
  settings = Marshal.load(Marshal.dump(base))
  server = (settings["server"] || {}).merge("host" => "127.0.0.1", "port" => PLAIN_RELAY_PORT, "secret_key_base" => "")
  server["max_connections"] = SERVER_MAX_CONNECTIONS if server.key?("max_connections")
  settings["server"] = server
  settings["logging"] = (settings["logging"] || {}).merge("severity" => "warn", "colorize" => false)
  limits = settings["game_limits"] || {}
  %w[max_active_games max_rooms_in_memory max_connections_per_network max_new_rooms_per_network_per_hour].each { |key| limits[key] = LIFTED }
  settings["game_limits"] = limits
  shares = [0.10, 0.25, 0.50, 1.0]
  settings["game_cost"] = {"list_of_relay_only_shares" => shares, "list_of_games_on_tls_listener" => shares.map { LIFTED.to_f },
                           "list_of_games_through_proxy" => shares.map { LIFTED.to_f }}
  settings["tls_listener"] = {"host" => target_private, "port" => RELAY_PORT,
                              "key_file" => "/opt/amber-bench/tls/game.key", "cert_file" => "/opt/amber-bench/tls/game.crt",
                              "max_connections_per_visitor" => LIFTED, "new_connections_per_visitor_per_minute" => LIFTED,
                              "max_open_connections" => LIFTED}
  settings
end

# The amber commit the relay's shard.lock pins (`version: ...+git.commit.<sha>`).
def relay_amber_commit(kit_repo, kit_commit)
  lock = YAML.safe_load(run!("git", "-C", kit_repo, "show", "#{kit_commit}:sample_game/relay/shard.lock"))
  version = lock.dig("shards", "amber", "version").to_s
  version[/git\.commit\.([0-9a-f]{40})\z/, 1] or abort "the relay's shard.lock pins amber without a commit: #{version}"
end

# The relay trees a session builds. AC5 builds one: the cells file's kit_commit as bin/game_relay in
# relay_home. A cells file with kit_builds (AC11's collector sessions: [{"label": "before",
# "kit_commit": ...}, {"label": "after", ...}]) builds one relay per entry, each from its own kit
# commit and the Amber that commit's shard.lock pins, as bin/game_relay_<label> in relay_home_<label>.
# relay_load is built once, from the build named by generator_kit (default the last).
# A build may name its own "compiler" (AC11's before cell: AC5's D-new beside D-new-9). One
# Homebrew prefix holds one agent-crystal version, so each compiler gets its own builder
# (builder_roles): the cells file's compiler builds on p1-loadgen, the next on p2-loadgen.
def list_of_kit_builds(plan, kit_repo)
  list = plan["kit_builds"] || [{"label" => nil, "kit_commit" => plan.fetch("kit_commit")}]
  generator_label = plan.fetch("generator_kit", list.last["label"])
  list.map do |build|
    label = build["label"]
    abort "kit_builds label #{label.inspect} must be a plain name" if label && !label.match?(/\A[a-z0-9]+\z/)
    commit = run!("git", "-C", kit_repo, "rev-parse", build.fetch("kit_commit")).strip
    compiler = build.fetch("compiler", plan.fetch("compiler"))
    abort "kit build #{label}: relay_load builds with the cells file's compiler #{plan["compiler"]}, not #{compiler}" if label == generator_label && compiler != plan["compiler"]
    {"label" => label, "kit_commit" => commit, "relay_amber_commit" => relay_amber_commit(kit_repo, commit),
     "compiler" => compiler, "builder" => builder_roles(plan).fetch(compiler),
     "kit_dir" => label ? "/opt/amber-bench/kit-#{label}" : "/opt/amber-bench/kit",
     "relay_binary" => label ? "game_relay_#{label}" : "game_relay",
     "relay_home" => label ? "/opt/amber-bench/relay_home_#{label}" : "/opt/amber-bench/relay_home",
     "relay_public" => label ? "relay_public_#{label}" : "relay_public",
     "build_dir" => label ? "game-#{label}" : "game", "builds_generator" => label == generator_label}
  end
end

# The load generator that builds with each compiler a session uses: {"D-new-9" => "p1-loadgen",
# "D-new" => "p2-loadgen"}, the cells file's compiler first, then each kit build's in order.
def builder_roles(plan)
  list = ([plan.fetch("compiler")] + plan.fetch("kit_builds", []).map { |build| build["compiler"] }).compact.uniq
  abort "#{list.size} compilers need #{list.size} builders, more than the #{plan.fetch("pairs")} load generators" if list.size > plan.fetch("pairs")
  list.each_with_index.map { |compiler, index| [compiler, "p#{index + 1}-loadgen"] }.to_h
end

# Files a relay entry needs that a kit commit may predate (AC11: the collector recorder, added in
# kit#19, compiled into the before relay too), copied from relay_entry_files_from into a tree that
# lacks them. Returns the paths copied.
def copy_relay_entry_files(plan, kit_repo, build, builder_ip)
  from = plan["relay_entry_files_from"] or return []
  plan.fetch("relay_entry_files", []).reject { |path| system("git", "-C", kit_repo, "cat-file", "-e", "#{build["kit_commit"]}:#{path}", err: File::NULL) }.each do |path|
    run!("bash", "-o", "pipefail", "-c", "git -C #{kit_repo} show #{from}:#{path} | ssh #{SSH_OPTS.join(" ")} root@#{builder_ip} 'cat > #{build["kit_dir"]}/#{path}'")
  end
end

# The remote config of one pair (read by remote/run_game_cells.rb): the cells file's ramp, hold and
# pass-rule settings, the target's private address and interfaces, and the run's environment.
def game_run_config(plan, k, target_private:, target_interface:, loadgen_interface:, environment:)
  {
    "pair" => k, "target_private" => target_private, "relay_port" => RELAY_PORT,
    "target_interface" => target_interface, "loadgen_interface" => loadgen_interface,
    "ca_file" => "/opt/amber-bench/tls/game.crt", "out_dir" => "/opt/amber-bench/results/game",
    "relay_environment" => {"AMBER_ENV" => "production",
                            "AMBER_LOGGING_SEVERITY" => "warn", "AMBER_LOGGING_COLORIZE" => "false"},
    "generator_arguments" => plan.fetch("generator_arguments"), "generator_processes" => plan.fetch("generator_processes", 1),
    "ramp_steps" => plan.fetch("ramp_steps"), "step_seconds" => plan.fetch("step_seconds"), "warmup_seconds" => plan.fetch("warmup_seconds"),
    "hold_steps" => plan.fetch("hold_steps"), "hold_step_seconds" => plan.fetch("hold_step_seconds"),
    "hold_warmup_seconds" => plan.fetch("hold_warmup_seconds"), "hold_attempts" => plan.fetch("hold_attempts"),
    "p99_limit_ms" => plan.fetch("p99_limit_ms"), "memory_floor_kb" => plan.fetch("memory_floor_kb"),
    "settle_seconds" => plan.fetch("settle_seconds"), "environment" => environment,
    "diagnostic_phases" => plan["diagnostic_phases"],
  }
end

# EXTRA_RUN_CONFIG (plan, pair) returns keys merged into a pair's remote config; RUNNER is the
# remote script that reads it (AC11 runs remote/run_ac11_cells.rb with its transport cells).
def ac5_session(cells_path, kit_repo, alongside = [], runner: "run_game_cells.rb", &extra_run_config)
  plan = JSON.parse(File.read(cells_path))
  refuse_unfilled_values!(cells_path, plan)
  preflight!(alongside)
  AptPins.require_available!(LOCK.fetch("apt"))
  kit_repo = File.expand_path(kit_repo)
  card = plan.fetch("card")
  kit_commit = run!("git", "-C", kit_repo, "rev-parse", plan.fetch("kit_commit")).strip
  status = run!("git", "-C", kit_repo, "status", "--porcelain", "--", "tooling/relay_load", "src", "sample_game/relay")
  abort "refusing to start: commit the kit's relay and generator first\n#{status}" unless status.strip.empty?
  amber_for_relay = relay_amber_commit(kit_repo, kit_commit)
  list_of_builds = list_of_kit_builds(plan, kit_repo)
  list_of_builds.each { |build| run!("git", "-C", REPO, "cat-file", "-e", "#{build["relay_amber_commit"]}^{commit}") }
  started = Time.now.utc
  session_id = "#{plan.fetch("session_prefix", card.downcase)}-#{started.strftime("%Y%m%d%H%M")}"
  $scope = session_id
  expiry = (started + MAX_DROPLET_HOURS * 3600).strftime("%Y%m%d%H%M")
  out_dir = File.join(ROUND28, card, session_id)
  abort "#{out_dir} exists" if File.exist?(out_dir)
  FileUtils.mkdir_p(File.join(out_dir, "session"))
  generated = File.join(ENV.fetch("CLAUDE_JOB_DIR", "/tmp") + "/tmp", "round28-generated-#{session_id}")
  render_generated(generated, compilers: [plan.fetch("compiler")], builder_compilers: builder_roles(plan).map { |compiler, role| [role, [compiler]] }.to_h)
  amber_commit = run!("git", "-C", REPO, "rev-parse", "HEAD").strip
  record = {"card" => card, "session_id" => session_id, "started_at" => started.iso8601, "amber_harness_commit" => amber_commit,
            "kit_repository" => "amberframework/amber_game_kit", "kit_commit" => kit_commit, "relay_amber_commit" => amber_for_relay,
            "kit_builds" => list_of_builds, "cells_file" => File.basename(cells_path), "plan" => plan, "lock" => LOCK,
            "prices" => prices([plan["target_size"], plan["loadgen_size"]].uniq), "droplets" => {},
            "target_host_class" => host_class_gate(plan), "host_class_attempts" => [], "rejected_droplets" => []}
  gate = record["target_host_class"]
  begin
    vpc = create_vpc(session_id, plan.fetch("region"))
    record["vpc"] = {"id" => vpc["id"], "name" => vpc["name"], "ip_range" => vpc["ip_range"]}
    pairs = (1..plan.fetch("pairs")).to_a
    specs = pairs.flat_map { |k| [["p#{k}-target", plan["target_size"]], ["p#{k}-loadgen", plan["loadgen_size"]]] }
    log "creating machines#{gate ? "; targets gated on BogoMIPS #{gate["bogomips"]} ± #{(gate["tolerance"] * 100).round(2)}%, at most #{gate["max_attempts"]} droplets each" : ""}"
    # One pipeline per machine: create (a target replaced until it lands on the host class,
    # host_class_gate.rb), push the harness, set up. Load generators set up while targets are gated.
    droplets = record["droplets"]
    in_threads(specs) do |role, size|
      droplet = create_droplet_on_host_class(role, "#{TAG}-#{session_id}-#{role}-exp#{expiry}", size, plan["region"], vpc["id"],
                                             role.end_with?("target") ? gate : nil, record["host_class_attempts"], record["rejected_droplets"])
      $mutex.synchronize { droplets[role] = droplet }
      push_harness(droplet, generated)
      builds_here = builder_roles(plan).value?(role)
      script = role.end_with?("loadgen") ? "bash /opt/amber-bench/harness/remote/setup_loadgen.sh #{builds_here ? "yes compilers-#{role}.tsv" : "no"}" : "bash /opt/amber-bench/harness/remote/setup_target.sh"
      File.write(File.join(out_dir, "session", "setup-#{role}.log"), ssh!(droplet["public_ip"], script))
      log "#{role} set up"
    end
    File.write(File.join(out_dir, "session", "host-class-attempts.json"), JSON.pretty_generate(record["host_class_attempts"]) + "\n")

    # Build: the kit at its commit and the relay's pinned amber, both from git archive (a commit
    # names its content), each on its compiler's builder (builder_roles: p1-loadgen for the cells
    # file's compiler, which also builds relay_load).
    builder_roles(plan).each_value do |role|
      rsync!("root@#{droplets[role]["public_ip"]}:/opt/amber-bench/results/compiler-install-*", "#{out_dir}/session/") rescue log("no compiler install log on #{role}")
    end
    build_dir = File.join(out_dir, "build")
    local_bin = File.join(generated, "bin")
    FileUtils.rm_rf(local_bin)
    FileUtils.mkdir_p(local_bin)
    binary_sha = {}
    record["relay_amber_shards"] = {}
    list_of_builds.each do |build|
      builder = droplets.fetch(build["builder"])
      kit_dir = build["kit_dir"]
      ssh!(builder["public_ip"], "rm -rf #{kit_dir}; mkdir -p #{kit_dir}/sample_game/relay/lib/amber")
      run!("bash", "-o", "pipefail", "-c", "git -C #{kit_repo} archive #{build["kit_commit"]} | ssh #{SSH_OPTS.join(" ")} root@#{builder["public_ip"]} 'tar -x -C #{kit_dir}'")
      run!("bash", "-o", "pipefail", "-c", "git -C #{REPO} archive #{build["relay_amber_commit"]} | ssh #{SSH_OPTS.join(" ")} root@#{builder["public_ip"]} 'tar -x -C #{kit_dir}/sample_game/relay/lib/amber'")
      build["relay_entry_files_copied"] = copy_relay_entry_files(plan, kit_repo, build, builder["public_ip"])
      # Amber's own runtime shards (Mica and Beryl from 2.0.0-beta.17 on) beside it in the relay's lib/,
      # installed by the pinned minecart from Amber's shard.lock at that commit, checksums checked.
      shards = install_shards({}, build["relay_amber_commit"], builder["public_ip"], "#{kit_dir}/sample_game/relay")
      record["relay_amber_shards"] = build["label"] ? record["relay_amber_shards"].merge(build["label"] => shards) : shards
      log "building #{build["relay_binary"]}#{build["builds_generator"] ? " and relay_load" : ""} at kit #{build["kit_commit"][0, 12]} (amber #{build["relay_amber_commit"][0, 12]}) with #{build["compiler"]} on #{build["builder"]}"
      extra = build["label"] ? " #{build["label"]} #{plan.fetch("relay_entry", "src/relay.cr")} #{build["builds_generator"] ? "yes" : "no"}" : ""
      ssh!(builder["public_ip"], "bash /opt/amber-bench/harness/remote/build_game.sh #{build["compiler"]} '#{plan.fetch("relay_build_flags").join(" ")}' '#{plan.fetch("generator_build_flags").join(" ")}'#{extra}")
      rsync!("root@#{builder["public_ip"]}:/opt/amber-bench/results/build/", "#{build_dir}/")
      rsync!("root@#{builder["public_ip"]}:/opt/amber-bench/bin/#{build["relay_binary"]}", "#{local_bin}/")
      rsync!("root@#{builder["public_ip"]}:/opt/amber-bench/bin/relay_load", "#{local_bin}/") if build["builds_generator"]
      rsync!("root@#{builder["public_ip"]}:/opt/amber-bench/#{build["relay_public"]}/", "#{generated}/#{build["relay_public"]}/")
      binary_sha.merge!(File.read(File.join(build_dir, build["build_dir"], "binaries.sha256")).lines.to_h { |l| l.split.reverse })
    end
    primary = list_of_builds.find { |build| build["builds_generator"] } || list_of_builds.last
    builder = droplets.fetch(primary["builder"])
    log "built: #{binary_sha}"

    # One self-signed ECDSA P-256 certificate naming every target's private address, which the
    # generator checks (--ca-file), as phones check the live relay's.
    target_ips = pairs.map { |k| droplets["p#{k}-target"]["vpc_ip"] }
    ssh!(builder["public_ip"], "mkdir -p /opt/amber-bench/tls && cd /opt/amber-bench/tls && openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes " \
                               "-keyout game.key -out game.crt -days 3 -subj /CN=amber-game-bench -addext 'subjectAltName=#{target_ips.map { |ip| "IP:#{ip}" }.join(",")}' 2>/dev/null; " \
                               "openssl x509 -in game.crt -noout -text > /opt/amber-bench/results/build/#{primary["build_dir"]}/tls-certificate.txt; sha256sum game.crt >> /opt/amber-bench/results/build/#{primary["build_dir"]}/tls-certificate.txt")
    rsync!("root@#{builder["public_ip"]}:/opt/amber-bench/tls/", "#{generated}/tls/")
    rsync!("root@#{builder["public_ip"]}:/opt/amber-bench/results/build/#{primary["build_dir"]}/tls-certificate.txt", "#{build_dir}/#{primary["build_dir"]}/")

    in_threads(droplets.keys) do |role|
      droplet = droplets[role]
      rsync!("#{local_bin}/", "root@#{droplet["public_ip"]}:/opt/amber-bench/bin/")
      rsync!("#{generated}/tls/", "root@#{droplet["public_ip"]}:/opt/amber-bench/tls/")
      sums = ssh!(droplet["public_ip"], "cd /opt/amber-bench/bin && sha256sum #{binary_sha.keys.join(" ")}")
      sums.lines.each { |l| sha, name = l.split; raise "binary hash mismatch on #{role}" unless binary_sha[name] == sha }
      next unless role.end_with?("target")
      list_of_builds.each do |build|
        settings = relay_settings(kit_production_settings(kit_repo, build["kit_commit"]), droplet["vpc_ip"])
        File.write(File.join(out_dir, "session", "relay-production-#{role}#{build["label"] ? "-#{build["label"]}" : ""}.yml"), settings.to_yaml)
        home = build["relay_home"]
        ssh!(droplet["public_ip"], "mkdir -p #{home}/config/environments /var/lib/amber-bench && cat > #{home}/config/environments/production.yml <<'EOF'\n#{settings.to_yaml}EOF")
        rsync!("#{generated}/#{build["relay_public"]}/", "root@#{droplet["public_ip"]}:#{home}/public/")
      end
    end

    pairs.each do |k|
      target = droplets["p#{k}-target"]
      loadgen = droplets["p#{k}-loadgen"]
      pub = ssh!(loadgen["public_ip"], "cat /root/.ssh/target_key.pub").strip
      ssh!(target["public_ip"], "grep -qF '#{pub}' /root/.ssh/authorized_keys || echo '#{pub}' >> /root/.ssh/authorized_keys")
      ssh!(loadgen["public_ip"], "ssh -i /root/.ssh/target_key -o BatchMode=yes -o StrictHostKeyChecking=accept-new root@#{target["vpc_ip"]} true")
      dir = File.join(out_dir, "pairs", "pair#{k}")
      FileUtils.mkdir_p(dir)
      ssh!(target["public_ip"], "iperf3 -s -1 -D")
      sleep 1
      File.write(File.join(dir, "iperf3.json"), ssh!(loadgen["public_ip"], "iperf3 -c #{target["vpc_ip"]} -t 10 -J"))
      File.write(File.join(dir, "ping.txt"), ssh!(loadgen["public_ip"], "ping -c 20 -i 0.2 #{target["vpc_ip"]}"))
      File.write(File.join(dir, "loadgen-host.txt"), host_facts(loadgen))
      File.write(File.join(dir, "target-host.txt"), host_facts(target))
    end

    in_threads(pairs) do |k|
      target = droplets["p#{k}-target"]
      loadgen = droplets["p#{k}-loadgen"]
      environment = {
        "card" => card, "session_id" => session_id, "pair" => k, "region" => plan["region"], "target" => target, "loadgen" => loadgen,
        "vpc" => record["vpc"], "amber_harness_commit" => amber_commit, "kit_commit" => kit_commit, "relay_amber_commit" => amber_for_relay,
        "compiler" => plan["compiler"], "compiler_lock" => LOCK.dig("compilers", plan["compiler"]),
        "compiler_version" => File.read(File.join(build_dir, primary["build_dir"], "compiler-version.txt")).strip,
        "relay_build_command" => File.read(File.join(build_dir, primary["build_dir"], "relay-build-command.txt")).strip,
        "generator_build_command" => File.read(File.join(build_dir, primary["build_dir"], "generator-build-command.txt")).strip,
        "binary_sha256" => binary_sha, "relay_link_ldd" => File.read(File.join(build_dir, primary["build_dir"], "#{primary["relay_binary"]}-link-ldd.txt")),
        "relay_link_symbol_families" => File.read(File.join(build_dir, primary["build_dir"], "#{primary["relay_binary"]}-link-symbol-families.tsv")),
        "tls_certificate_file" => "build/#{primary["build_dir"]}/tls-certificate.txt",
        "relay_settings_file" => "session/relay-production-p#{k}-target#{primary["label"] ? "-#{primary["label"]}" : ""}.yml",
        "kit_builds" => list_of_builds,
        "apt_lock" => LOCK["apt"], "image" => LOCK["image"], "prices" => record["prices"],
        "target_host" => File.read(File.join(out_dir, "pairs", "pair#{k}", "target-host.txt")),
        "loadgen_host" => File.read(File.join(out_dir, "pairs", "pair#{k}", "loadgen-host.txt")),
      }
      config = game_run_config(plan, k, target_private: target["vpc_ip"], target_interface: interface_for(target),
                               loadgen_interface: interface_for(loadgen), environment: environment)
      config = config.merge(extra_run_config.call(plan, k)) if extra_run_config
      if plan["kit_builds"]
        config["relay_builds"] = list_of_builds.to_h { |build| [build["label"], {"binary" => "/opt/amber-bench/bin/#{build["relay_binary"]}", "home" => build["relay_home"]}] }
      end
      ssh!(loadgen["public_ip"], "cat > /opt/amber-bench/game_config.json <<'EOF'\n#{JSON.pretty_generate(config)}\nEOF")
      log "pair#{k} game cells starting"
      begin
        File.write(File.join(out_dir, "session", "run_game_cells-pair#{k}.log"),
                   ssh!(loadgen["public_ip"], "timeout #{plan.fetch("pair_deadline_seconds")} ruby /opt/amber-bench/harness/remote/#{runner} /opt/amber-bench/game_config.json"))
      ensure
        FileUtils.mkdir_p(File.join(out_dir, "pair#{k}"))
        rsync!("root@#{loadgen["public_ip"]}:/opt/amber-bench/results/game/", "#{out_dir}/pair#{k}/")
        log "pair#{k} results fetched"
      end
    end
    record["finished_at"] = Time.now.utc.iso8601
  rescue => e
    record["error"] = "#{e.class}: #{e.message}"
    log "SESSION ERROR #{record["error"][0, 2000]}"
  ensure
    begin
      record["target_journals"] = save_target_journals(record["droplets"], out_dir)
    rescue => e
      log "journals not saved: #{e.message[0, 200]}"
    end
    File.write(File.join(out_dir, "session", "host-class-attempts.json"), JSON.pretty_generate(record["host_class_attempts"]) + "\n")
    begin
      destroy_everything(out_dir)
    rescue => e
      record["cleanup_error"] = e.message
      log "CLEANUP FAILED, check the DigitalOcean account now: #{e.message}"
    end
    record["destroyed_at"] = Time.now.utc.iso8601
    record["droplet_hours"] = record["droplets"].to_h do |role, d|
      [role, ((Time.parse(record["destroyed_at"]) - Time.parse(d["created_at"])) / 3600.0).round(3)]
    end
    record["rejected_droplets_cost_usd"] = rejected_droplet_cost(record["rejected_droplets"], record["prices"]).round(4)
    record["estimated_cost_usd"] = (record["droplets"].sum { |role, d| record["droplet_hours"][role] * record["prices"].dig(d["size"], "hourly_usd").to_f } +
                                    record["rejected_droplets_cost_usd"]).round(4)
    record["wall_hours"] = ((Time.parse(record["destroyed_at"]) - started) / 3600.0).round(3)
    record["timeline"] = $timeline
    File.write(File.join(out_dir, "session", "session.json"), JSON.pretty_generate(record) + "\n")
    log "session record written; estimated cost $#{record["estimated_cost_usd"]}"
  end
  abort "session failed: #{record["error"]}" if record["error"]
  abort "cleanup failed: #{record["cleanup_error"]}" if record["cleanup_error"]
  puts out_dir
end

if __FILE__ == $PROGRAM_NAME
  case ARGV.shift
  when "session"
    alongside_index = ARGV.index("--alongside")
    ac5_session(ARGV.fetch(0), ARGV.fetch(1), alongside_index ? ARGV.fetch(alongside_index + 1).split(",") : [])
  when "cleanup"
    $scope = ARGV[0]
    destroy_everything(nil)
  else abort File.read(__FILE__).lines[1, 4].join
  end
end
