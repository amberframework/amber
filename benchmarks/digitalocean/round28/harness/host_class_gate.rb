# Round 28 host-class gate: a target droplet is measured only on the DigitalOcean host class the
# comparison sessions ran on. Session ac11f3-202612052122 landed its three $4 targets on hosts at
# BogoMIPS 3,991, 4,589 and 4,988 against 5,387 for all six targets of ac11-202612050815 and
# ac11f2-202612051936; its relay spent 30 to 40% more CPU per message and the session was stopped.
#
# A cells file opts in with
#   "target_host_class": {"bogomips": 5387, "tolerance": 0.01, "max_attempts": 6}
# Each target is read right after it boots (before setup, build or any phase). A target outside
# bogomips × (1 ± tolerance), or one whose BogoMIPS cannot be read, is destroyed and a replacement is
# created in the same VPC, up to max_attempts droplets per target; then the session fails, and its
# ensure step destroys every droplet. Load generators are read and recorded the same way, ungated.
# Every attempt (role, droplet id, CPU model, BogoMIPS, verdict, created and destroyed times) goes
# into the session record (session/session.json host_class_attempts) and session/host-class-attempts.json.
#
# Needs round28.rb (doctl_json, ssh!, create_droplet, wait_for_ssh, log).

HOST_CLASS_DEFAULTS = {"tolerance" => 0.01, "max_attempts" => 6}.freeze
# Minutes one target attempt takes (create with --wait, cloud-init, read, delete), for the dry-run's
# churn cost. smoke/check_host_class_gate.rb measured 2.3 min per attempt on 2026-12-06 (create 18 s,
# boot and read 77 to 95 s, delete 12 s, AC11/ac11f4-hostcheck); 3 leaves room for a slow API.
HOST_CLASS_MINUTES_PER_ATTEMPT = 3
CPU_FACTS_SCRIPT = "lscpu; echo '== cpuinfo'; grep -m1 -i '^bogomips' /proc/cpuinfo || true"

# The cells file's gate with its defaults filled in, or nil when the plan has none.
def host_class_gate(plan)
  gate = plan["target_host_class"] or return nil
  gate = HOST_CLASS_DEFAULTS.merge(gate)
  abort "target_host_class.bogomips must be a positive number" unless gate["bogomips"].is_a?(Numeric) && gate["bogomips"].positive?
  abort "target_host_class.tolerance must be between 0 and 0.2" unless gate["tolerance"].is_a?(Numeric) && gate["tolerance"].between?(0, 0.2)
  abort "target_host_class.max_attempts must be an integer from 1 to 10" unless gate["max_attempts"].is_a?(Integer) && gate["max_attempts"].between?(1, 10)
  gate
end

def host_class_range(gate)
  [gate["bogomips"] * (1 - gate["tolerance"]), gate["bogomips"] * (1 + gate["tolerance"])]
end

# {"model_name" => "DO-Regular", "bogomips" => 5387.34} from lscpu output (with /proc/cpuinfo's
# "bogomips : ..." line as a fallback); nil for a value that is not there.
def parse_cpu_facts(text)
  model = text[/^Model name:\s*(.+)$/, 1]&.strip
  bogomips = text[/^BogoMIPS:\s*([\d.]+)/, 1] || text[/^bogomips\s*:\s*([\d.]+)/i, 1]
  {"model_name" => model, "bogomips" => bogomips&.to_f}
end

def host_class_matches?(facts, gate)
  low, high = host_class_range(gate)
  bogomips = facts["bogomips"]
  !bogomips.nil? && bogomips >= low && bogomips <= high
end

# The droplet's CPU facts, read over ssh; an unreadable host gives nil values (and the error text).
def read_cpu_facts(droplet)
  parse_cpu_facts(ssh!(droplet["public_ip"], CPU_FACTS_SCRIPT))
rescue => e
  {"model_name" => nil, "bogomips" => nil, "read_error" => e.message.lines.first.to_s.strip[0, 300]}
end

# Deletes one droplet by id and waits until DigitalOcean no longer knows it (about 5 minutes at
# most). Raises when it is still there; the session's ensure step then deletes by tag as usual.
def destroy_droplet(droplet)
  30.times do
    system("doctl", "compute", "droplet", "delete", droplet["id"].to_s, "--force", out: File::NULL, err: File::NULL)
    _, status = Open3.capture2e("doctl", "compute", "droplet", "get", droplet["id"].to_s, "--format", "ID", "--no-header")
    return Time.now.utc.iso8601 unless status.success?
    sleep 10
  end
  raise "droplet #{droplet["name"]} id=#{droplet["id"]} still exists after delete"
end

# One attempt's record, for the session record and host-class-attempts.json.
def host_class_attempt(role, attempt, droplet, facts, verdict)
  {"role" => role, "attempt" => attempt, "droplet_id" => droplet["id"], "name" => droplet["name"], "size" => droplet["size"],
   "model_name" => facts["model_name"], "bogomips" => facts["bogomips"], "read_error" => facts["read_error"],
   "verdict" => verdict, "created_at" => droplet["created_at"], "destroyed_at" => nil}.reject { |key, value| key == "read_error" && value.nil? }
end

# Creates ROLE's droplet NAME and, when GATE is set (targets), keeps replacing it until its BogoMIPS
# is in the gate's range, at most gate["max_attempts"] droplets. Appends every attempt to
# LIST_OF_ATTEMPTS (under $mutex) and every destroyed droplet to LIST_OF_REJECTED (for the cost).
# Returns the droplet that passed (or, ungated, the only one) with ssh up. Raises when no attempt
# matches; every droplet this call created is destroyed by then (the last one too).
def create_droplet_on_host_class(role, name, size, region, vpc_id, gate, list_of_attempts, list_of_rejected)
  attempts = gate ? gate["max_attempts"] : 1
  attempts.times do |index|
    facts = nil
    droplet = create_droplet(name, size, region, vpc_id)
    begin
      wait_for_ssh(droplet)
    rescue => e
      raise unless gate
      facts = {"model_name" => nil, "bogomips" => nil, "read_error" => e.message[0, 300]}
    end
    facts ||= read_cpu_facts(droplet)
    verdict = if gate.nil? then "recorded (not gated)"
              elsif host_class_matches?(facts, gate) then "accepted"
              else "rejected"
              end
    attempt = host_class_attempt(role, index + 1, droplet, facts, verdict)
    $mutex.synchronize { list_of_attempts << attempt }
    log "#{role} attempt #{index + 1}: droplet #{droplet["id"]} #{facts["model_name"] || "?"} BogoMIPS #{facts["bogomips"] || "unread"} -> #{verdict}"
    return droplet.merge("model_name" => facts["model_name"], "bogomips" => facts["bogomips"]) unless verdict == "rejected"
    attempt["destroyed_at"] = destroy_droplet(droplet)
    $mutex.synchronize { list_of_rejected << droplet.merge("destroyed_at" => attempt["destroyed_at"]) }
  end
  low, high = host_class_range(gate)
  raise "no #{role} on the host class after #{attempts} attempts (BogoMIPS #{low.round(2)} to #{high.round(2)} wanted; " \
        "got #{list_of_attempts.select { |each_attempt| each_attempt["role"] == role }.map { |each_attempt| each_attempt["bogomips"] || "unread" }.join(", ")})"
end

# Before the ensure step destroys the droplets: each target's journal of this boot and its kernel
# ring buffer, gzip-compressed on the target and copied into OUT_DIR/target-journals/<role>.*.
# Best effort with a bound: a target that does not answer within LIMIT seconds is skipped (and
# logged), so a dead host never holds up the destruction.
def save_target_journals(droplets, out_dir, limit: 300)
  dir = File.join(out_dir, "target-journals")
  FileUtils.mkdir_p(dir)
  targets = droplets.select { |role, droplet| role.end_with?("target") && droplet["public_ip"] }
  threads = targets.map do |role, droplet|
    Thread.new do
      ssh!(droplet["public_ip"], "journalctl -b --no-pager -o short-unix | gzip -c > /root/#{role}.journal.txt.gz; " \
                                 "dmesg -T 2>/dev/null | gzip -c > /root/#{role}.dmesg.txt.gz; true")
      rsync!("root@#{droplet["public_ip"]}:/root/#{role}.journal.txt.gz", "#{dir}/")
      rsync!("root@#{droplet["public_ip"]}:/root/#{role}.dmesg.txt.gz", "#{dir}/")
      log "#{role} journal and dmesg saved"
    rescue => e
      log "#{role} journal not saved: #{e.message.lines.first.to_s.strip[0, 200]}"
    end
  end
  deadline = Time.now + limit
  threads.each do |thread|
    next if thread.join([deadline - Time.now, 0].max)
    log "journal copy still running at the #{limit} s bound; continuing to destroy"
    thread.kill
  end
  Dir[File.join(dir, "*")].map { |path| File.basename(path) }.sort
end

# The hours and dollars of the droplets the gate destroyed (they bill too).
def rejected_droplet_cost(list_of_rejected, prices)
  list_of_rejected.sum do |droplet|
    hours = (Time.parse(droplet["destroyed_at"]) - Time.parse(droplet["created_at"])) / 3600.0
    hours * prices.dig(droplet["size"], "hourly_usd").to_f
  end
end
