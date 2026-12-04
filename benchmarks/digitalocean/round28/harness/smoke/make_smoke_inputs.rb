#!/usr/bin/ruby
# AC11 local smoke: writes the folder smoke/run_container_smoke.sh runs in, from the same functions
# the droplet session uses: the kit and the relay's Amber as git archives at the cells file's
# commits, the relay's production YAML with AC5's caps lifted (TLS listener on 127.0.0.1), and the
# pair's remote config (ac5_game.rb game_run_config plus AC11's transport cells), with this
# harness folder beside them.
#   /usr/bin/ruby smoke/make_smoke_inputs.rb cells/AC11-smoke.json KIT_REPO OUT_FOLDER
require_relative "../ac11_game"

cells_path, kit_repo, out = ARGV.fetch(0), File.expand_path(ARGV.fetch(1)), File.expand_path(ARGV.fetch(2))
plan = JSON.parse(File.read(cells_path))
check_transport_cells!(plan)
kit_commit = run!("git", "-C", kit_repo, "rev-parse", plan.fetch("kit_commit")).strip
amber_for_relay = relay_amber_commit(kit_repo, kit_commit)
FileUtils.rm_rf(out)
FileUtils.mkdir_p(File.join(out, "inputs"))
run!("git", "-C", kit_repo, "archive", "-o", File.join(out, "inputs", "kit.tar"), kit_commit)
run!("git", "-C", REPO, "archive", "-o", File.join(out, "inputs", "amber.tar"), amber_for_relay)
File.write(File.join(out, "inputs", "production.yml"), relay_settings(kit_production_settings(kit_repo, kit_commit), "127.0.0.1").to_yaml)
environment = {"card" => plan["card"], "session_id" => "#{plan["session_prefix"]}-local", "pair" => 1, "machine" => "Apple container on m4-mini-02, target and load generator in one",
               "amber_harness_commit" => run!("git", "-C", REPO, "rev-parse", "HEAD").strip, "kit_commit" => kit_commit, "relay_amber_commit" => amber_for_relay}
config = game_run_config(plan, 1, target_private: "127.0.0.1", target_interface: "lo", loadgen_interface: "lo", environment: environment) # the target is this machine; secret-scan-gate:allow
           .merge(ac11_run_config(plan, 1))
File.write(File.join(out, "inputs", "game_config.json"), JSON.pretty_generate(config))
run!("rsync", "-a", "--exclude", "generated", "#{HARNESS}/", File.join(out, "harness/"))
FileUtils.cp(File.join(HARNESS, "smoke", "run_container_smoke.sh"), out)
puts "kit #{kit_commit}, relay Amber #{amber_for_relay}; inputs in #{out}"
