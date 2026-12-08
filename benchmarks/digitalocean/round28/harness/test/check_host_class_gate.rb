#!/usr/bin/ruby
# Laptop check of host_class_gate.rb with doctl, ssh and rsync stubbed: stand-in executables first
# on PATH serve droplet create/get/delete from a state file and answer lscpu with the BogoMIPS the
# scenario hands each new droplet. No droplet is created and nothing leaves this machine.
#   /usr/bin/ruby test/check_host_class_gate.rb [FOLDER]   (FOLDER is emptied and reused)
require "json"
require "fileutils"

FOLDER = File.expand_path(ARGV[0] || File.join(ENV.fetch("CLAUDE_JOB_DIR", "/tmp") + "/tmp", "host-class-gate-fixture"))
FileUtils.rm_rf(FOLDER)
STUB_BIN = File.join(FOLDER, "bin")
STATE = File.join(FOLDER, "state.json")
FileUtils.mkdir_p(STUB_BIN)

# State: "queue" maps a role to the BogoMIPS each next droplet of that role gets (nil: lscpu fails);
# "live" maps droplet id to its record; "calls" logs every doctl call.
File.write(File.join(STUB_BIN, "doctl"), <<~RUBY)
  #!/usr/bin/ruby
  require "json"
  STATE = ENV.fetch("HOST_CLASS_STUB_STATE")
  state = JSON.parse(File.read(STATE))
  state["calls"] << ARGV.join(" ")
  args = ARGV.dup
  case args[0, 3]
  when %w[compute droplet create]
    name = args[3]
    role = name[/-(p\\d+-(?:target|loadgen)|calibration)-exp/, 1]
    bogomips = state["queue"].fetch(role).shift
    state["next_id"] += 1
    id = state["next_id"]
    ip = "203.0.113.\#{id}"
    state["live"][id.to_s] = {"name" => name, "public_ip" => ip}
    state["bogomips_by_ip"][ip] = bogomips
    File.write(STATE, JSON.generate(state))
    puts JSON.generate([{"id" => id, "name" => name, "image" => {"id" => 255376831},
                         "networks" => {"v4" => [{"type" => "public", "ip_address" => ip}, {"type" => "private", "ip_address" => "10.160.0.\#{id}"}]}}])
  when %w[compute droplet delete]
    state["live"].delete(args[3])
    File.write(STATE, JSON.generate(state))
  when %w[compute droplet get]
    File.write(STATE, JSON.generate(state))
    if state["live"].key?(args[3])
      puts args[3]
    else
      warn "Error: GET https://api.digitalocean.com/v2/droplets/\#{args[3]}: 404 The resource you were accessing could not be found."
      exit 1
    end
  else
    warn "stub doctl: unexpected \#{ARGV.join(" ")}"
    exit 2
  end
RUBY

File.write(File.join(STUB_BIN, "ssh"), <<~RUBY)
  #!/usr/bin/ruby
  require "json"
  state = JSON.parse(File.read(ENV.fetch("HOST_CLASS_STUB_STATE")))
  ip = ARGV.find { |arg| arg.start_with?("root@") }.to_s.sub("root@", "")
  exit 255 unless state["bogomips_by_ip"].key?(ip)
  command = ARGV.last
  exit 0 if command.start_with?("cloud-init")
  script = $stdin.read
  if script.include?("lscpu")
    bogomips = state["bogomips_by_ip"][ip]
    if bogomips.nil?
      warn "ssh: connect to host \#{ip} port 22: Connection refused"
      exit 255
    end
    puts "Architecture: x86_64", "Model name:                              DO-Regular", "BogoMIPS:                                \#{format("%.2f", bogomips)}"
    puts "== cpuinfo", "bogomips\\t: \#{format("%.2f", bogomips)}"
  end
RUBY

File.write(File.join(STUB_BIN, "rsync"), <<~RUBY)
  #!/usr/bin/ruby
  source, dest = ARGV[-2], ARGV[-1]
  File.write(File.join(dest, File.basename(source.split(":").last)), "stub copy of \#{source}\\n")
RUBY
%w[doctl ssh rsync].each { |name| File.chmod(0o755, File.join(STUB_BIN, name)) }

ENV["PATH"] = "#{STUB_BIN}:#{ENV["PATH"]}"
ENV["HOST_CLASS_STUB_STATE"] = STATE
require_relative "../round28"
require_relative "../host_class_gate"

$failures = []
def check(label, actual, expected)
  if actual == expected
    puts "ok    #{label}: #{actual.inspect}"
  else
    puts "FAIL  #{label}: got #{actual.inspect}, want #{expected.inspect}"
    $failures << label
  end
end

def start_state(queue)
  File.write(STATE, JSON.generate({"queue" => queue, "next_id" => 0, "live" => {}, "bogomips_by_ip" => {}, "calls" => []}))
end

def state
  JSON.parse(File.read(STATE))
end

def name_for(role)
  "amber-capacity-ac11f4-202612060000-#{role}-exp202612060300"
end

gate = host_class_gate({"target_host_class" => {"bogomips" => 5387}})

# --- the gate's settings and range --------------------------------------------------------------
check("defaults: 1% tolerance, 6 attempts", gate, {"tolerance" => 0.01, "max_attempts" => 6, "bogomips" => 5387})
check("no target_host_class: no gate", host_class_gate({}), nil)
check("range 5333.13 to 5440.87", host_class_range(gate).map { |value| value.round(2) }, [5333.13, 5440.87])
[[5387.34, true], [5333.2, true], [5440.8, true], [5333.0, false], [5441.0, false], [4988.28, false], [3990.62, false], [nil, false]].each do |bogomips, wanted|
  check("BogoMIPS #{bogomips.inspect} matches", host_class_matches?({"bogomips" => bogomips}, gate), wanted)
end
h2f7 = JSON.parse(File.read(File.join(__dir__, "..", "cells", "H2F-7-single-stream.json")))
check("cells/H2F-7-single-stream.json opts in at 5387 ± 1%, 6 attempts", host_class_gate(h2f7), {"tolerance" => 0.01, "max_attempts" => 6, "bogomips" => 5387})

# --- lscpu parsing, on H2F-6's two recorded targets: both would have been replaced -----------------
recorded = (1..2).map { |pair| parse_cpu_facts(File.read(File.join(__dir__, "..", "..", "H2F-6", "h2f6ss-202612080146", "pairs", "pair#{pair}", "target-host.txt"))) }
check("H2F-6's targets parsed", recorded.map { |facts| facts["bogomips"] }, [3990.62, 4988.34])
check("H2F-6's targets rejected", recorded.map { |facts| host_class_matches?(facts, gate) }, [false, false])
check("/proc/cpuinfo fallback", parse_cpu_facts("bogomips\t: 5387.33\n")["bogomips"], 5387.33)

# --- scenario A: two slow hosts, then the class --------------------------------------------------
start_state("p1-target" => [3990.62, 4589.21, 5387.34])
attempts = []
rejected = []
droplet = create_droplet_on_host_class("p1-target", name_for("p1-target"), "s-1vcpu-512mb-10gb", "nyc1", "vpc-1", gate, attempts, rejected)
check("A: the third droplet is kept", [droplet["id"], droplet["bogomips"], droplet["model_name"]], [3, 5387.34, "DO-Regular"])
check("A: verdicts per attempt", attempts.map { |attempt| [attempt["attempt"], attempt["droplet_id"], attempt["bogomips"], attempt["verdict"]] },
      [[1, 1, 3990.62, "rejected"], [2, 2, 4589.21, "rejected"], [3, 3, 5387.34, "accepted"]])
check("A: rejected droplets deleted by id, kept one alive", [state["calls"].grep(/droplet delete/), state["live"].keys], [["compute droplet delete 1 --force", "compute droplet delete 2 --force"], ["3"]])
check("A: replacements created in the same VPC", state["calls"].grep(/droplet create/).map { |call| call[/--vpc-uuid (\S+)/, 1] }, %w[vpc-1 vpc-1 vpc-1])
check("A: destroyed time on each rejected attempt and droplet", [attempts.map { |attempt| !attempt["destroyed_at"].nil? }, rejected.map { |each_droplet| each_droplet["id"] }], [[true, true, false], [1, 2]])

# --- scenario B: no matching host in max_attempts: fails with every droplet destroyed -------------
start_state("p2-target" => [4988.28, 4988.28, 4988.28, 5387.34])
attempts = []
rejected = []
error = begin
  create_droplet_on_host_class("p2-target", name_for("p2-target"), "s-1vcpu-512mb-10gb", "nyc1", "vpc-1", gate.merge("max_attempts" => 3), attempts, rejected)
  nil
rescue => e
  e.message
end
check("B: fails after 3 attempts", error, "no p2-target on the host class after 3 attempts (BogoMIPS 5333.13 to 5440.87 wanted; got 4988.28, 4988.28, 4988.28)")
check("B: never creates a fourth", state["calls"].grep(/droplet create/).size, 3)
check("B: every droplet it created is gone", state["live"], {})
check("B: three attempts recorded, all rejected", attempts.map { |attempt| attempt["verdict"] }, %w[rejected rejected rejected])

# --- scenario C: an unreadable host is replaced; 5340 (inside 1%) is kept --------------------------
start_state("p3-target" => [nil, 5340.0])
attempts = []
droplet = create_droplet_on_host_class("p3-target", name_for("p3-target"), "s-1vcpu-512mb-10gb", "nyc1", "vpc-1", gate, attempts, [])
check("C: unreadable then 5340 kept", attempts.map { |attempt| [attempt["bogomips"], attempt["verdict"], attempt.key?("read_error")] }, [[nil, "rejected", true], [5340.0, "accepted", false]])
check("C: one droplet alive", state["live"].keys, [droplet["id"].to_s])

# --- scenario D: a load generator is recorded, never replaced -------------------------------------
start_state("p1-loadgen" => [3990.62])
attempts = []
droplet = create_droplet_on_host_class("p1-loadgen", name_for("p1-loadgen"), "s-8vcpu-16gb-intel", "nyc1", "vpc-1", nil, attempts, [])
check("D: load generator recorded, not gated", attempts.map { |attempt| [attempt["role"], attempt["bogomips"], attempt["verdict"]] }, [["p1-loadgen", 3990.62, "recorded (not gated)"]])
check("D: no delete", state["calls"].grep(/delete/), [])

# --- round28.rb's own machines: H2F-6's two slow targets replaced, the rest recorded --------------
start_state("p1-target" => [3990.62, 5387.34], "p1-loadgen" => [3990.62], "p2-target" => [4988.28, 5387.34], "p2-loadgen" => [4200.0], "calibration" => [3990.62])
# One machine at a time: the stub's state file has no lock.
def in_threads(work_items)
  work_items.each { |work_item| yield work_item }
end
record = {"session_id" => "h2f7ss-202612090000", "vpc" => {"id" => "vpc-1"}, "droplets" => {}, "target_host_class" => gate, "host_class_attempts" => [], "rejected_droplets" => []}
create_machines([["p1-target", "s-1vcpu-512mb-10gb"], ["p1-loadgen", "s-8vcpu-16gb-intel"], ["p2-target", "s-1vcpu-512mb-10gb"], ["p2-loadgen", "s-8vcpu-16gb-intel"], ["calibration", "s-4vcpu-8gb-intel"]],
                record, "202612090300", "nyc1")
check("E: both kept targets are on the class", record["droplets"].select { |role, _| role.end_with?("target") }.map { |role, each_droplet| [role, each_droplet["bogomips"]] }, [["p1-target", 5387.34], ["p2-target", 5387.34]])
check("E: attempts and verdicts", record["host_class_attempts"].map { |attempt| [attempt["role"], attempt["verdict"]] },
      [["p1-target", "rejected"], ["p1-target", "accepted"], ["p1-loadgen", "recorded (not gated)"], ["p2-target", "rejected"], ["p2-target", "accepted"], ["p2-loadgen", "recorded (not gated)"], ["calibration", "recorded (not gated)"]])
check("E: five machines alive, two targets destroyed", [state["live"].size, record["rejected_droplets"].size], [5, 2])

# --- journals before destruction, and the rejected droplets' cost ---------------------------------
start_state("p1-target" => [5387.34], "p1-loadgen" => [3990.62])
target = create_droplet_on_host_class("p1-target", name_for("p1-target"), "s-1vcpu-512mb-10gb", "nyc1", "vpc-1", gate, [], [])
loadgen = create_droplet_on_host_class("p1-loadgen", name_for("p1-loadgen"), "s-8vcpu-16gb-intel", "nyc1", "vpc-1", nil, [], [])
saved = save_target_journals({"p1-target" => target, "p1-loadgen" => loadgen}, File.join(FOLDER, "session-out"))
check("journal and dmesg saved for targets only", saved, %w[p1-target.dmesg.txt.gz p1-target.journal.txt.gz])
cost = rejected_droplet_cost([{"size" => "s-1vcpu-512mb-10gb", "created_at" => "2026-12-06T00:00:00Z", "destroyed_at" => "2026-12-06T00:06:00Z"}],
                             {"s-1vcpu-512mb-10gb" => {"hourly_usd" => 0.00595}})
check("a rejected $4 target for 6 minutes costs $0.000595", cost.round(6), 0.000595)

FileUtils.rm_rf(FOLDER)
puts
puts $failures.empty? ? "all host class checks passed" : "#{$failures.size} FAILED: #{$failures.join("; ")}"
exit($failures.empty? ? 0 : 1)
