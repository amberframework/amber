#!/usr/bin/ruby
# Laptop check of the load-generator steal rule on session h2f6-202612080154's recorded files: which
# minutes are disturbed, what a disturbed hold decides, the bounded repeats (remote/run_ac11_cells.rb
# with its phases replayed from the recording), and the two analyzers.
#   /usr/bin/ruby test/check_loadgen_steal.rb [FOLDER]   (FOLDER is emptied and reused)
require "json"
require "fileutils"
FOLDER = File.expand_path(ARGV[0] || File.join(ENV.fetch("CLAUDE_JOB_DIR", "/tmp") + "/tmp", "loadgen-steal-fixture"))
RECORDED = File.expand_path("../../AC11/h2f6-202612080154", __dir__)
FileUtils.rm_rf(FOLDER)
FileUtils.mkdir_p(FOLDER)

$failures = []
def check(label, actual, expected)
  if actual == expected
    puts "ok    #{label}: #{actual.inspect}"
  else
    puts "FAIL  #{label}: got #{actual.inspect}, want #{expected.inspect}"
    $failures << label
  end
end

# --- the runner, loaded with H2F-7's plan and no machine ------------------------------------------
plan = JSON.parse(File.read(File.join(__dir__, "..", "cells", "AC11-H2F7.json")))
config_path = File.join(FOLDER, "config.json")
File.write(config_path, JSON.generate(plan.merge("pair" => 1, "target_private" => "192.0.2.1", "relay_port" => 8443, "out_dir" => FOLDER, "loadgen_interface" => "eth1",
                                                 "target_interface" => "eth1", "ca_file" => "x", "relay_environment" => {})))
ARGV.replace([config_path])
require_relative "../remote/run_ac11_cells"

# A recorded H2F-6 phase ("pair1/after-h2/hold-1-200games") with the rule's reading of its minutes.
def recorded(phase)
  dir = File.join(RECORDED, phase)
  record = JSON.parse(File.read(File.join(dir, "steps.json")))
  record.merge("loadgen_steal" => Ac11Measures.loadgen_steal(dir, LOADGEN_STEAL_LIMIT, record["list_of_steps"].size))
end

# --- which minutes are disturbed --------------------------------------------------------------------
check("H2F-7's limit and repeats", [LOADGEN_STEAL_LIMIT, DISTURBED_REPEATS], [0.005, 2])
disturbed = Dir[File.join(RECORDED, "pair*", "*", "hold-*")].sort.to_h { |dir| [dir.sub("#{RECORDED}/", ""), recorded(dir.sub("#{RECORDED}/", ""))["loadgen_steal"]] }
check("H2F-6's 18 holds: the four the rule sets aside, and their disturbed minutes", [disturbed.size, disturbed.reject { |_, steal| steal["disturbed_minutes"].empty? }.map { |phase, steal| [phase, steal["disturbed_minutes"]] }],
      [18, [["pair1/after-h2/hold-1-200games", [4]], ["pair1/after-h2/hold-2-175games", (1..9).to_a], ["pair1/after-h2/hold-3-150games", (1..10).to_a], ["pair3/after-h1/hold-1-225games", [7, 8, 9, 10]]]])
quiet = disturbed.values.select { |steal| steal["disturbed_minutes"].empty? }.flat_map { |steal| steal["minutes"].map { |minute| minute["steal_share"] } }
check("the 14 quiet holds stay at 0.14% or less", (quiet.max * 100).round(2), 0.14)
check("the ninth minute, reported by three of four generators, is judged too", disturbed["pair1/after-h2/hold-2-175games"]["minutes"].last, {"minute" => 9, "steal_share" => 0.20958, "disturbed" => true})
check("no recorded hold has a partial minute", disturbed.values.flat_map { |steal| steal["minutes"] }.count { |minute| minute["partial"] }, 0)
samples = [[0.0, 0, 0, 0, 0, 0, 0, 0, 0], [60.0, 100, 0, 0, 895, 0, 0, 0, 5], [120.0, 200, 0, 0, 1789, 0, 0, 0, 11]].map { |row| row.map(&:to_f) }
check("0.5% exactly is quiet, 0.6% is over", [[0, 60], [60, 120]].map { |from, to| Ac11Measures.steal_share(samples, from, to) > 0.005 }, [false, true])
check("a minute the samples do not cover has no reading", Ac11Measures.steal_share(samples, 120, 180), nil)
cut = File.join(FOLDER, "cut")
FileUtils.mkdir_p(cut)
File.write(File.join(cut, "loadgen_proc_stat.tsv"), "header\n" + samples.map { |row| row.join("\t") }.join("\n") + "\n")
File.write(File.join(cut, "relay_load.g0.jsonl"), JSON.generate("games" => 1, "measured_from_unix_s" => 0.0, "measured_to_unix_s" => 60.0) + "\n")
check("a hold cut off inside a minute nobody reported gets that stretch judged", Ac11Measures.loadgen_steal(cut, 0.005, 10).values_at("minutes", "stopping_minute_disturbed"),
      [[{"minute" => 1, "steal_share" => 0.005, "disturbed" => false}, {"minute" => 2, "steal_share" => 0.006, "disturbed" => true, "partial" => true}], true])

# --- what a hold decides ------------------------------------------------------------------------------
verdicts = {"pair1/after-h2/hold-1-200games" => "undecided", "pair3/after-h1/hold-1-225games" => "undecided", "pair2/after-h2/hold-1-200games" => "held", "pair2/after-h1/hold-1-225games" => "failed"}
check("a disturbed failure and a disturbed pass both decide nothing", verdicts.keys.map { |phase| Ac11Measures.hold_verdict(recorded(phase)) }, verdicts.values)

# --- the repeats: run_cell with its phases replayed ---------------------------------------------------
$replay = []
$ran = []
$now = 0
def log(_message); end
def wire_figures(_dir, _record); {}; end
def has_time_for?(seconds, reserve = 0); $now + seconds + reserve + 60 <= PAIR_DEADLINE_SECONDS; end
def phase(name, _steps, _seconds, _warmup, **options)
  $ran << [name.split("/").last, options.fetch(:stops_on_strain, true)]
  record = $replay.shift
  record = recorded(record) if record.is_a?(String)
  record.merge("phase" => name)
end

CELL = LIST_OF_CELLS.last
def replay(list, now: 0, cells_left: 0)
  $replay = list
  $ran = []
  $now = now
  result = {}
  run_cell(CELL, true, result, cells_left)
  [$ran.map(&:first), result["holds"].map { |hold| hold["verdict"] }, result["ceiling_players"], result["undecided_games"]]
end
RAMP = "pair1/after-h2/ramp"
NOISY_800 = "pair1/after-h2/hold-1-200games"
QUIET_800 = "pair2/after-h2/hold-1-200games"
QUIET_FAILURE = "pair2/after-h1/hold-1-225games"
check("H2F-6 pair 1: the disturbed 800 hold runs again, and the quiet repeat decides", replay([RAMP, NOISY_800, QUIET_800]),
      [%w[ramp hold-1-200games hold-1-200games-repeat1], %w[undecided held], 800, []])
check("two repeats at most, then the next lower count; 800 stays open above a held 700", replay([RAMP, NOISY_800, NOISY_800, NOISY_800, QUIET_800]),
      [%w[ramp hold-1-200games hold-1-200games-repeat1 hold-1-200games-repeat2 hold-2-175games], %w[undecided undecided undecided held], 700, [200]])
check("a quiet failure at 700 closes the open 800 too", replay([RAMP, NOISY_800, NOISY_800, NOISY_800, QUIET_FAILURE, QUIET_800])[1..-1], [%w[undecided undecided undecided failed held], 600, []])
check("a quiet failure is not repeated", replay([RAMP, QUIET_FAILURE, QUIET_800]), [%w[ramp hold-1-200games hold-2-175games], %w[failed held], 700, []])
check("steal throughout: nothing held, three counts open", replay([RAMP] + [NOISY_800] * 9)[2..-1], [nil, [200, 175, 150]])
check("no repeat when the two cells still to run need the time", replay([RAMP, NOISY_800, QUIET_800], now: 6000, cells_left: 2)[0], %w[ramp hold-1-200games hold-2-175games])
check("no phase that would pass the deadline: the ramp is skipped and every count stays open", replay([], now: 9000), [[], [], nil, plan["ramp_steps"]])
stopped_by_steal = recorded(RAMP).merge("loadgen_steal" => {"stopping_minute_disturbed" => true, "disturbed_minutes" => [9], "minutes" => []})
check("a ramp stopped in a disturbed minute runs again", replay([stopped_by_steal, RAMP, QUIET_800]), [%w[ramp ramp-repeat1 hold-1-200games], %w[held], 800, []])
check("a ramp never undisturbed leaves the counts above its last pass open", replay([stopped_by_steal] * 3 + [QUIET_800])[2..-1], [800, [225, 250, 275, 300, 325, 350, 375]])

# --- the 700-player phase -------------------------------------------------------------------------------
$replay = [NOISY_800, QUIET_800]
$ran = []
$now = 0
run_equal_load(CELL, true, {})
check("equal load: strain stops off, repeated when disturbed", $ran, [["equal-load-175games", false], ["equal-load-175games-repeat1", false]])
check("strain stops are left out of the generator's command", [true, false].map { |stops| generator_command([175], 60, 60, "r", [], stops_on_strain: stops).include?("--strain-on-loss") }, [true, false])
orders = (1..3).map { |pair| Ac11Measures.transport_order(plan["transport_cells"], pair).map { |cell| cell["label"] } }
check("over three pairs every cell runs first, second and third once", orders.transpose.map(&:sort).uniq, [%w[after-h1 after-h2 before]])

# --- the analyzers --------------------------------------------------------------------------------------
def analyze(script, *arguments)
  `/usr/bin/ruby #{File.join(__dir__, "..", script)} #{arguments.join(" ")} 2>&1`
end
old_session = File.join(FOLDER, "h2f6-202612080154")
FileUtils.mkdir_p(old_session)
Dir[File.join(RECORDED, "{session,pairs,pair[0-9]}")].each { |path| File.symlink(path, File.join(old_session, File.basename(path))) }
table = analyze("analyze_ac11_final.rb", old_session)
check("H2F-6's medians are unchanged", table.include?("| after-h2 | 600 | 800 | 800 | 0 |"), true)
check("its disturbed holds are tabled", table.include?("| 1 | after-h2 | hold-1-200games | failed (recorded before the rule; undecided under it) | 4 | 4 (0.9%) | 0.87% |"), true)
ramp_table = analyze("analyze_ramp_step.rb", old_session, 700)
check("H2F-6's 700-player medians are reproduced", ramp_table.include?("| median | after-h2 | 21.49 | 172.2 | 24.3 | 4 | +7.8%, +1.9% |"), true)
check("its pair 2 after-h1 step is marked disturbed", ramp_table.include?("| 2 | after-h1 | 19.93 | 169.4 | 31.0 | 2 |  | 1 | 7 (8.6%) | passed |"), true)

# A new session made of H2F-6's holds: each cell's equal-load phase is five minutes of a recorded hold.
new_session = File.join(FOLDER, "h2f7-fixture")
FileUtils.mkdir_p(File.join(new_session, "session"))
File.write(File.join(new_session, "session", "session.json"), JSON.generate("plan" => plan))
equal_load = {"before" => "before/hold-2-200games", "after-h1" => "after-h1/hold-2-200games", "after-h2" => "after-h2/hold-1-200games"}
(1..3).each do |pair|
  transports = equal_load.to_h do |label, phase|
    source = recorded("pair2/#{phase}")
    record = source.merge("phase" => "#{label}/equal-load-175games", "list_of_steps" => [175] * 5, "steps" => source["steps"][1, 5])
    noisy = recorded(NOISY_800)["loadgen_steal"]
    is_open = pair == 3 && label == "after-h2"
    runs = is_open ? {"" => noisy, "-repeat1" => noisy, "-repeat2" => noisy} : {"" => noisy, "-repeat1" => source["loadgen_steal"]}
    runs.each do |suffix, steal|
      dir = File.join(new_session, "pair#{pair}", label, "equal-load-175games#{suffix}")
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "steps.json"), JSON.generate(record.merge("loadgen_steal" => steal)))
    end
    hold = source.merge("phase" => "#{label}/hold-1")
    [label, {"label" => label, "position" => 1, "ceiling_players" => is_open ? 700 : 800, "undecided_games" => is_open ? [200] : [], "ramp" => {"steps" => []}, "holds" => [hold]}]
  end
  transports["after-h2"].merge!("ceiling_players" => nil, "undecided_games" => [200, 175]) if pair == 2
  File.write(File.join(new_session, "pair#{pair}", "summary-pair#{pair}.json"), JSON.generate("pair" => pair, "transport_order" => equal_load.keys, "transports" => transports))
end
ramp_table = analyze("analyze_ramp_step.rb", new_session)
check("700 players: five minutes, CPU and KiB per pair against h1", ramp_table.lines.grep(/^\| 1 \| after-h2/), ["| 1 | after-h2 | 22.31 | 181.6 | 39.8 | #{recorded(QUIET_800)["steps"][1, 5].sum { |step| step["gc_collections"] }} | +9.4%, +10.3% | 5 | none | passed |\n"])
check("a pair still disturbed after its repeats is left out of the median", [ramp_table.lines.grep(/^\| 3 \| after-h2/).first.include?("| 4 (0.9%) | passed; pair left out of the medians |"), ramp_table.lines.grep(/^\| median \| after-h2/).first.include?("| pairs 1, 2 |")], [true, true])
table = analyze("analyze_ac11_final.rb", new_session)
check("open counts give the median as a range", table.lines.grep(/^\| after-(h1|h2) \|/).first(2), ["| after-h1 | 800 | 800 | 800 | 0 |\n", "| after-h2 | 700 | 700 to 800 (undecided) | 800 | 0 |\n"])

FileUtils.rm_rf(FOLDER)

puts
puts $failures.empty? ? "all load-generator steal checks passed" : "#{$failures.size} FAILED: #{$failures.join("; ")}"
exit($failures.empty? ? 0 : 1)
