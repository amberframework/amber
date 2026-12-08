#!/usr/bin/ruby
# Round 28 benchmark harness, laptop side (PLAN: vault plans/amber-capacity-2026-12-03/PLAN.md).
#
#   /usr/bin/ruby round28.rb session cells/AC0.json   # whole card: create, set up, build, calibrate, run, fetch, destroy
#   /usr/bin/ruby round28.rb resolve cells/AC0.json   # refresh the apt pins in tools.lock.json on fresh droplets
#   /usr/bin/ruby round28.rb cleanup [SESSION_ID]     # destroy every droplet tagged amber-capacity (or one session's) and its VPC
#   /usr/bin/ruby round28.rb preflight                # refuse to start while an earlier session's droplets exist
#   /usr/bin/ruby round28.rb session cells/AC1-core.json --alongside ac1-202612032010
#                                                     # start while the named sessions are still running
#   /usr/bin/ruby round28.rb check_apt_pins [--update] # every apt pin against Ubuntu's signed indexes (check_apt_pins.rb)
#
# Every droplet carries the tag amber-capacity, its session's tag amber-capacity-<session id>, and
# an expiry time in its name; the session destroys its own droplets and VPC in an ensure step and
# saves a doctl listing as proof. A session started --alongside others leaves theirs alone.
require "json"
require "open3"
require "fileutils"
require "time"
require "digest"
require "shellwords"
require_relative "check_apt_pins"
require_relative "host_class_gate"

HARNESS = __dir__
ROUND28 = File.expand_path("..", HARNESS)
REPO = File.expand_path("../../../..", HARNESS)
LOCK_PATH = File.join(HARNESS, "tools.lock.json")
LOCK = JSON.parse(File.read(LOCK_PATH))
TAG = "amber-capacity"
KEY = File.expand_path("~/.ssh/agentc_droplets_id_ed25519")
SSH_OPTS = ["-i", KEY, "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
            "-o", "LogLevel=ERROR", "-o", "ConnectTimeout=15", "-o", "ServerAliveInterval=30"]
PORT = 41019
MAX_DROPLET_HOURS = 3.0
VPC_CANDIDATES = (160..175).map { |n| "10.#{n}.0.0/20" }
$timeline = []
$mutex = Mutex.new

def log(message)
  line = "#{Time.now.utc.iso8601} #{message}"
  $mutex.synchronize do
    puts line
    $stdout.flush
    $timeline << line
  end
end

def run!(*cmd, input: nil)
  out, status = Open3.capture2e(*cmd, stdin_data: input.to_s)
  raise "failed (#{status.exitstatus}): #{cmd.join(" ")[0, 300]}\n#{out[-4000, 4000] || out}" unless status.success?
  out
end

def doctl_json(*args)
  JSON.parse(run!("doctl", *args, "--output", "json"))
end

def ssh!(ip, script)
  run!("ssh", *SSH_OPTS, "root@#{ip}", "bash -s", input: script)
end

def rsync!(source, dest)
  run!("rsync", "-az", "-e", "ssh #{SSH_OPTS.join(" ")}", source, dest)
end

# One line of compilers.tsv: an official tarball from the downloads table, or crystal-alpha from
# pinned Homebrew (brew, homebrew/core and tap commits, and the package version).
def compiler_line(chain, compiler)
  if (brew = compiler["homebrew"])
    "#{chain}\thomebrew\t#{brew.values_at("brew_commit", "core_commit", "tap_commit", "compiler_version").join(" ")}\n"
  else
    "#{chain}\tdownload\t#{compiler.fetch("download")}\n"
  end
end

# A binary's compiler and flags: its own, or the cells file's defaults.
def binary_compiler(plan, spec)
  spec.fetch("compiler", plan["compiler"])
end

def binary_flags(plan, spec)
  spec.fetch("build_flags", plan["build_flags"])
end

# The compilers a round28.rb session builds with: the cells file's default and each binary's own.
def session_compilers(plan)
  binaries = plan.fetch("binaries", {"head" => {"commit" => "HEAD"}})
  ([plan["compiler"]] + binaries.values.map { |spec| binary_compiler(plan, spec) }).compact.uniq
end

# The compilers.tsv lines for *list_of_compilers* (names in tools.lock.json "compilers"): only the
# compilers a session builds with are installed, plus D-old, which build_server.sh uses for the
# calibration responder and the idle-connection holder. The builder has one Homebrew prefix, which
# holds one agent-crystal version, so a session may name at most one Homebrew compiler.
def compilers_tsv(list_of_compilers)
  list_of_compilers.each { |chain| abort "compiler #{chain} is not in tools.lock.json compilers" unless LOCK.fetch("compilers").key?(chain) }
  homebrew = list_of_compilers.select { |chain| LOCK.dig("compilers", chain, "homebrew") }
  abort "compilers #{homebrew.join(" and ")} both install agent-crystal from Homebrew; one session can use only one of them" if homebrew.size > 1
  list_of_compilers.map { |chain| compiler_line(chain, LOCK.dig("compilers", chain)) }.join
end

# The remote scripts read plain text rendered from the lock, so the base image needs no JSON tool.
# *compilers* are the compilers the session builds with (compilers_tsv).
def render_generated(dir, compilers:)
  FileUtils.rm_rf(dir)
  FileUtils.mkdir_p(dir)
  LOCK.fetch("apt").each do |role, rows|
    File.write(File.join(dir, "apt-#{role}.txt"), rows.map { |row| "#{row["spec"]} #{row["sha256"]}\n" }.join)
  end
  LOCK.fetch("apt_wanted").each { |role, names| File.write(File.join(dir, "apt-wanted-#{role}.txt"), names.join("\n") + "\n") }
  File.write(File.join(dir, "downloads.tsv"), LOCK.fetch("downloads").map { |name, d| "#{name}\t#{d["url"]}\t#{d["sha256"]}\n" }.join)
  File.write(File.join(dir, "compilers.tsv"), compilers_tsv(compilers))
  File.write(File.join(dir, "h2tools-sources.txt"), LOCK.fetch("h2tools", {}).fetch("sources", []).join("\n") + "\n")
end

# The shard.yml and shard.lock a binary builds with: the benchmark override named by the binary's
# "shards" key (tools.lock.json benchmark_shards, e.g. AC3's Beryl 7ae0e3b), or the repository's own
# at the binary's commit. Returns {"shard.yml" => text, "shard.lock" => text, or nil when the commit has none, "source" => description}.
def shard_files(spec, commit)
  if (name = spec["shards"])
    entry = LOCK.fetch("benchmark_shards").fetch(name)
    dir = File.join(HARNESS, entry.fetch("dir"))
    {"shard.yml" => File.read(File.join(dir, "shard.yml")), "shard.lock" => File.read(File.join(dir, "shard.lock")),
     "source" => "harness/#{entry["dir"]} (tools.lock.json benchmark_shards #{name})"}
  else
    {"shard.yml" => run!("git", "-C", REPO, "show", "#{commit}:shard.yml"), "shard.lock" => (system("git", "-C", REPO, "cat-file", "-e", "#{commit}:shard.lock", err: File::NULL) ? run!("git", "-C", REPO, "show", "#{commit}:shard.lock") : nil),
     "source" => "the repository's shard.yml and shard.lock at #{commit}"}
  end
end

def user_data
  public_key = File.read("#{KEY}.pub").strip
  <<~YAML
    #cloud-config
    disable_root: false
    ssh_pwauth: false
    write_files:
      - path: /root/.ssh/authorized_keys
        permissions: "0600"
        content: |
          #{public_key}
    runcmd:
      - chage -d "$(date -I)" -E -1 root
  YAML
end

# The session this process owns: nil for the whole-harness commands (cleanup, resolve), else
# its session id. Cleanup and the proof listing cover only the owned scope.
$scope = nil

def scope_tag
  $scope ? "#{TAG}-#{$scope}" : TAG
end

def tagged_droplets
  doctl_json("compute", "droplet", "list", "--tag-name", scope_tag)
end

def our_vpcs
  doctl_json("vpcs", "list").select { |vpc| $scope ? vpc["name"] == "#{TAG}-#{$scope}" : vpc["name"].start_with?("#{TAG}-") }
end

# A cells file prepared before its commit is known holds a value that starts with FILL_IN in its
# place. Aborts, naming each one, before anything is fetched or created.
def refuse_unfilled_values!(cells_path, plan)
  unfilled = lambda do |value, path|
    case value
    when Hash then value.flat_map { |key, child| unfilled.(child, path + [key]) }
    when Array then value.each_with_index.flat_map { |child, index| unfilled.(child, path + [index]) }
    when /\AFILL_IN/ then ["  #{path.join(".")}: #{value}"]
    else []
    end
  end
  list = unfilled.(plan, [])
  abort "refusing to start: fill in these values of #{cells_path} and commit it first:\n#{list.join("\n")}" unless list.empty?
end

# Refuses to start while any amber-capacity droplet or VPC exists that does not belong to one of
# the ALONGSIDE sessions (sessions known to be running now, named on the command line).
def preflight!(alongside = [])
  allowed_tags = alongside.map { |id| "#{TAG}-#{id}" }
  left = doctl_json("compute", "droplet", "list", "--tag-name", TAG).reject { |d| (d["tags"] & allowed_tags).any? }
  abort "refusing to start: droplets tagged #{TAG} still exist: #{left.map { |d| d["name"] }.join(", ")} (run cleanup)" unless left.empty?
  vpcs = doctl_json("vpcs", "list").select { |vpc| vpc["name"].start_with?("#{TAG}-") }
                                   .reject { |vpc| alongside.include?(vpc["name"].delete_prefix("#{TAG}-")) }
  abort "refusing to start: VPCs from an earlier session exist: #{vpcs.map { |v| v["name"] }.join(", ")} (run cleanup)" unless vpcs.empty?
  status = run!("git", "-C", REPO, "status", "--porcelain", "--", "src", "benchmarks/schema_contract_http_server.cr", "benchmarks/digitalocean/round28/harness")
  abort "refusing to start: commit the source and harness first; a run must name a commit\n#{status}" unless status.strip.empty?
end

def ip_range_overlaps?(candidate_range, existing_range)
  base = ->(cidr) { cidr.split("/").first.split(".").map(&:to_i).pack("C4").unpack1("N") }
  prefix = ->(cidr) { cidr.split("/").last.to_i }
  shorter_prefix = [prefix.(candidate_range), prefix.(existing_range)].min
  shared_mask = (0xFFFFFFFF << (32 - shorter_prefix)) & 0xFFFFFFFF
  (base.(candidate_range) & shared_mask) == (base.(existing_range) & shared_mask)
end

def create_vpc(session, region)
  taken = doctl_json("vpcs", "list").map { |v| v["ip_range"] }
  range = VPC_CANDIDATES.find { |c| taken.none? { |t| ip_range_overlaps?(c, t) } } or abort "no free private range"
  vpc = doctl_json("vpcs", "create", "--name", "#{TAG}-#{session}", "--region", region, "--ip-range", range,
                   "--description", "Round 28 Amber capacity benchmark, temporary")
  vpc = vpc.first if vpc.is_a?(Array)
  log "created VPC #{vpc["name"]} #{vpc["id"]} #{range}"
  vpc
end

def create_droplet(name, size, region, vpc_id)
  row = doctl_json("compute", "droplet", "create", name, "--size", size, "--image", LOCK.dig("image", "id").to_s,
                   "--region", region, "--vpc-uuid", vpc_id, "--user-data", user_data, "--tag-names", [TAG, scope_tag].uniq.join(","), "--wait").first
  net = row.fetch("networks").fetch("v4")
  droplet = {"name" => name, "id" => row["id"], "size" => size, "region" => region, "image_id" => row.dig("image", "id"),
             "public_ip" => net.find { |n| n["type"] == "public" }["ip_address"],
             "vpc_ip" => net.find { |n| n["type"] == "private" }["ip_address"], "created_at" => Time.now.utc.iso8601}
  log "created droplet #{name} id=#{droplet["id"]} #{size} public=#{droplet["public_ip"]} private=#{droplet["vpc_ip"]}"
  droplet
end

def wait_for_ssh(droplet)
  60.times do
    _, status = Open3.capture2e("ssh", *SSH_OPTS, "root@#{droplet["public_ip"]}", "cloud-init status --wait >/dev/null; true")
    return if status.success?
    sleep 5
  end
  raise "ssh never came up on #{droplet["name"]}"
end

def push_harness(droplet, generated)
  ssh!(droplet["public_ip"], "mkdir -p /opt/amber-bench/harness")
  rsync!("#{HARNESS}/", "root@#{droplet["public_ip"]}:/opt/amber-bench/harness/")
  rsync!("#{generated}/", "root@#{droplet["public_ip"]}:/opt/amber-bench/harness/generated/")
end

def interface_for(droplet)
  ssh!(droplet["public_ip"], "ip -o -4 addr show | awk '$4 ~ /^#{droplet["vpc_ip"].gsub(".", "\\.")}\\// {print $2}'").strip
end

def host_facts(droplet)
  ssh!(droplet["public_ip"], "echo '== uname'; uname -a; echo '== os-release'; cat /etc/os-release; echo '== lscpu'; lscpu; echo '== meminfo'; head -5 /proc/meminfo")
end

# Destroys every droplet with the owned tag (one session's, or amber-capacity for a whole-harness
# cleanup) and the owned VPCs, retrying through transient API failures, and raises if anything is
# still there after about ten minutes. The proof file lists the owned scope and, for reference,
# every amber-capacity droplet still running (other sessions' included).
def destroy_everything(out_dir)
  log "destroying droplets tagged #{scope_tag}"
  remaining = nil
  vpcs_left = nil
  40.times do
    begin
      remaining = tagged_droplets
      unless remaining.empty?
        system("doctl", "compute", "droplet", "delete", "--tag-name", scope_tag, "--force", out: File::NULL, err: File::NULL)
        sleep 10
        next
      end
      our_vpcs.each { |vpc| system("doctl", "vpcs", "delete", vpc["id"], "--force", out: File::NULL, err: File::NULL) }
      vpcs_left = our_vpcs
      break if vpcs_left.empty?
    rescue => e
      log "cleanup retry after: #{e.message[0, 200]}"
    end
    sleep 15
  end
  if out_dir
    FileUtils.mkdir_p(File.join(out_dir, "cleanup"))
    listing = run!("doctl", "compute", "droplet", "list", "--tag-name", scope_tag, "--format", "ID,Name,Status")
    everyone = run!("doctl", "compute", "droplet", "list", "--tag-name", TAG, "--format", "ID,Name,Status,Tags")
    vpc_names = our_vpcs.map { |vpc| vpc["name"] }
    File.write(File.join(out_dir, "cleanup", "doctl-after.txt"),
               "checked_at #{Time.now.utc.iso8601}\n\n$ doctl compute droplet list --tag-name #{scope_tag}\n#{listing}\n" \
               "this session's VPC remaining: #{vpc_names.empty? ? "none" : vpc_names.join(", ")}\n\n" \
               "for reference, every droplet tagged #{TAG} (other running sessions' included):\n" \
               "$ doctl compute droplet list --tag-name #{TAG}\n#{everyone}\n")
  end
  left = (remaining || []).size + (vpcs_left || []).size
  if remaining.nil? || vpcs_left.nil? || left > 0
    raise "cleanup incomplete or unconfirmed: droplets #{(remaining || ["unknown"]).map { |r| r.is_a?(Hash) ? r["name"] : r }.join(", ")}; VPCs #{(vpcs_left || ["unknown"]).map { |v| v.is_a?(Hash) ? v["name"] : v }.join(", ")}"
  end
  log "cleanup verified: no droplets tagged #{scope_tag}, no owned VPCs"
end

def prices(sizes)
  doctl_json("compute", "size", "list").select { |s| sizes.include?(s["slug"]) }.to_h { |s| [s["slug"], {"hourly_usd" => s["price_hourly"], "monthly_usd" => s["price_monthly"]}] }
end

# A cell's directory name (PLAN section 3). AC0 and AC1: transport, chain, payload, connections,
# routes, binary label. AC3 cells add streams per connection (HTTP/2) and name the key-exchange
# setting instead of the binary (one binary per chain), plus the HPACK table and header trim when
# set: T2-Dnew-P1-C256-S10-R1002-KXmlkem, T2-Dnew-P0-C16-S10-R1002-KXmlkem-HPACK0, T2c-Dnew-P0-C16-S1-R1002.
def cell_name(cell, binary, kind)
  ac3 = cell.key?("kx") || cell.key?("streams")
  parts = [cell["transport"], cell["dependency_chain"].delete("-"), kind == "idle" ? "idle" : cell["payload"]]
  parts << "C#{cell["connections"]}" unless kind == "idle"
  parts << "S#{cell["streams"]}" if cell["streams"] && kind != "idle"
  parts << cell["routes"]
  parts << cell["env_tag"] if cell["env_tag"]
  parts << binary unless ac3
  parts << "KX#{cell["kx"]}" if cell["kx"]
  parts << "HPACK#{cell["hpack_table_size"]}" if cell["hpack_table_size"]
  parts << "trim" if cell["trim_response_headers"]
  parts << "LG#{cell["split_generators"]}x#{cell["generator_size"]}" if cell["split_generators"]
  name = parts.join("-")
  name += "-soak#{cell["measured_seconds"]}s" if kind == "soak"
  name
end

# Installs a binary's shards from the repository's shard.yml and shard.lock at its commit with
# `minecart install --frozen --without-development` on this machine (each dependency at its locked
# commit, its sha256-v2 checksum checked; a mismatch fails) and streams lib/ into the builder's
# source tree. minecart itself is checked against tools.lock.json local_tools first. A commit with
# no shard.lock installs nothing only when its shard.yml declares no runtime dependency (Round 27);
# otherwise, or when a locked dependency is missing from lib/, the session stops. Installs run one
# at a time (they share minecart's cache). Returns what was installed, for session.json.
# A binary spec naming tools.lock.json benchmark_shards (AC3's D-new on Beryl main) installs that
# harness-held shard.yml and shard.lock instead (shard_files).
SHARDS_INSTALL_LOCK = Mutex.new

def verified_minecart
  pin = LOCK.fetch("local_tools").fetch("minecart")
  path = File.realpath(run!("which", "minecart").strip)
  actual = Digest::SHA256.file(path).hexdigest
  raise "minecart at #{path} has sha256 #{actual}; tools.lock.json local_tools pins #{pin["sha256"]}" unless actual == pin["sha256"]
  path
end

def install_shards(spec, commit, builder_ip, src)
  files = shard_files(spec, commit)
  shard_yml = files["shard.yml"]
  unless files["shard.lock"]
    raise "#{commit} declares dependencies but has no shard.lock" if shard_yml.match?(/^dependencies:/)
    return {"source" => "no shard.lock and no runtime dependency at #{commit}", "installed" => {}}
  end
  lock = files["shard.lock"]
  locked = lock.scan(/^  ([\w-]+):\n((?:    .*\n)*)/).to_h do |name, body|
    [name, {"version" => body[/^    version: (\S+)/, 1], "checksum" => body[/^    checksum: (\S+)/, 1]}]
  end
  development = shard_yml[/^development_dependencies:\n((?:  .*\n|\n)*)/, 1].to_s.scan(/^  ([\w-]+):/).flatten
  runtime = locked.reject { |name, _| development.include?(name) }
  SHARDS_INSTALL_LOCK.synchronize do
    minecart = verified_minecart
    dir = File.join(ENV.fetch("CLAUDE_JOB_DIR", "/tmp") + "/tmp", "round28-shards-#{Process.pid}-#{File.basename(src)}")
    FileUtils.rm_rf(dir)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "shard.yml"), shard_yml)
    File.write(File.join(dir, "shard.lock"), lock)
    output, status = Open3.capture2e(minecart, "install", "--frozen", "--without-development", chdir: dir)
    raise "minecart install --frozen failed for #{commit}:\n#{output[-4000, 4000] || output}" unless status.success?
    present = Dir[File.join(dir, "lib", "*")].map { |lib| File.basename(lib) }
    missing = runtime.keys - present
    raise "locked dependencies missing from lib/ after install at #{commit}: #{missing.join(", ")}" unless missing.empty?
    unless present.empty?
      run!("bash", "-o", "pipefail", "-c",
           "tar -C #{Shellwords.escape(dir)} -cf - lib | ssh #{SSH_OPTS.map { |o| Shellwords.escape(o) }.join(" ")} root@#{Shellwords.escape(builder_ip)} #{Shellwords.escape("tar -x -C #{Shellwords.escape(src)}")}")
    end
    FileUtils.rm_rf(dir)
    {"source" => files["source"], "installed" => runtime,
     "minecart" => {"path" => minecart, "version" => run!(minecart, "--version").strip}, "minecart_output" => output}
  end
end

def in_threads(work_items)
  errors = []
  threads = work_items.map do |work_item|
    Thread.new do
      yield work_item
    rescue => e
      $mutex.synchronize { errors << e }
    end
  end
  threads.each(&:join)
  raise errors.first unless errors.empty?
end

# Creates every machine of SPECS ([role, size]) with ssh up into RECORD's droplets. Targets pass the
# cells file's target_host_class gate (host_class_gate.rb: a target on another host class is
# destroyed and replaced, up to max_attempts droplets, then this raises); every other machine's host
# class is recorded only.
def create_machines(specs, record, expiry, region)
  gate = record["target_host_class"]
  log "creating machines; #{gate ? "targets gated on BogoMIPS #{gate["bogomips"]} ± #{(gate["tolerance"] * 100).round(2)}%, at most #{gate["max_attempts"]} droplets each" : "no target host class gate"}"
  in_threads(specs) do |role, size|
    droplet = create_droplet_on_host_class(role, "#{TAG}-#{record["session_id"]}-#{role}-exp#{expiry}", size, region, record.dig("vpc", "id"),
                                           role.end_with?("target") ? gate : nil, record["host_class_attempts"], record["rejected_droplets"])
    $mutex.synchronize { record["droplets"][role] = droplet }
  end
end

def session(cells_path, alongside)
  plan = JSON.parse(File.read(cells_path))
  refuse_unfilled_values!(cells_path, plan)
  preflight!(alongside)
  AptPins.require_available!(LOCK.fetch("apt"))
  card = plan.fetch("card")
  started = Time.now.utc
  session_id = "#{plan.fetch("session_prefix", card.downcase)}-#{started.strftime("%Y%m%d%H%M")}"
  abort "session #{session_id} already exists; start the next one in a minute" if alongside.include?(session_id) || File.exist?(File.join(ROUND28, card, session_id))
  $scope = session_id
  expiry = (started + MAX_DROPLET_HOURS * 3600).strftime("%Y%m%d%H%M")
  out_dir = File.join(ROUND28, card, session_id)
  FileUtils.mkdir_p(File.join(out_dir, "session"))
  generated = File.join(ENV.fetch("CLAUDE_JOB_DIR", "/tmp") + "/tmp", "round28-generated-#{session_id}") # one folder per session: concurrent sessions each render, build and copy their own
  render_generated(generated, compilers: (["D-old"] + session_compilers(plan)).uniq)
  amber_commit = run!("git", "-C", REPO, "rev-parse", "HEAD").strip
  record = {"card" => card, "session_id" => session_id, "started_at" => started.iso8601, "amber_commit" => amber_commit,
            "cells_file" => File.basename(cells_path), "plan" => plan, "lock" => LOCK,
            "prices" => prices([plan["target_size"], plan["loadgen_size"], plan["calibration_size"], plan.dig("extra_loadgens", "size")].compact.uniq), "droplets" => {},
            "target_host_class" => host_class_gate(plan), "host_class_attempts" => [], "rejected_droplets" => []}
  begin
    vpc = create_vpc(session_id, plan.fetch("region"))
    record["vpc"] = {"id" => vpc["id"], "name" => vpc["name"], "ip_range" => vpc["ip_range"]}
    pairs = (1..plan.fetch("pairs")).to_a
    # "extra_loadgens" ({"size", "count"}) adds that many more load generators per pair, named
    # p<k>-gen<i>-loadgen, for cells that split their connections across them (split_generators).
    extra = plan["extra_loadgens"]
    specs = pairs.flat_map do |k|
      [["p#{k}-target", plan["target_size"]], ["p#{k}-loadgen", plan["loadgen_size"]]] +
        (extra ? (1..extra.fetch("count")).map { |i| ["p#{k}-gen#{i}-loadgen", extra.fetch("size")] } : [])
    end + [["calibration", plan["calibration_size"]]]
    create_machines(specs, record, expiry, plan["region"])
    droplets = record["droplets"]
    in_threads(droplets.values) { |d| push_harness(d, generated) }
    log "setting up machines"
    in_threads(droplets.keys) do |role|
      droplet = droplets[role]
      script = role.end_with?("loadgen") ? "bash /opt/amber-bench/harness/remote/setup_loadgen.sh #{role == "p1-loadgen" ? "yes" : "no"}" : "bash /opt/amber-bench/harness/remote/setup_target.sh"
      File.write(File.join(out_dir, "session", "setup-#{role}.log"), ssh!(droplet["public_ip"], script))
      log "#{role} set up"
    end

    # Every labeled binary is built on the first load generator from `git archive` of its commit;
    # "overlay" paths are taken from this session's commit, so an older tree runs today's
    # benchmark server file (and its diagnostics hook) unchanged otherwise.
    builder = droplets["p1-loadgen"]
    build_dir = File.join(out_dir, "build")
    begin
      rsync!("root@#{builder["public_ip"]}:/opt/amber-bench/results/compiler-install-*", "#{out_dir}/session/")
    rescue => e
      log "no Homebrew compiler install log on the builder: #{e.message[0, 120]}"
    end
    binaries = plan.fetch("binaries", {"head" => {"commit" => "HEAD"}})
    record["binaries"] = {}
    # Each binary builds in its own thread: a release build is one LLVM module, one core each.
    # AC3 cells files ("h2tools": true) also build the HTTP/2 load tools in a thread beside them.
    builds = binaries.each_with_index.map { |(label, spec), index| ["binary", label, spec, index] }
    builds << ["h2tools"] if plan["h2tools"]
    in_threads(builds) do |kind, label, spec, index|
      if kind == "h2tools"
        log "building the HTTP/2 load tools (OpenSSL, libev, c-ares, nghttp2, client tools) on the builder"
        ssh!(builder["public_ip"], "bash /opt/amber-bench/harness/remote/build_h2tools.sh")
        log "HTTP/2 load tools built"
        next
      end
      commit = spec["commit"] == "HEAD" ? amber_commit : run!("git", "-C", REPO, "rev-parse", spec.fetch("commit")).strip
      src = "/opt/amber-bench/src-#{label}"
      ssh!(builder["public_ip"], "rm -rf #{src}; mkdir -p #{src}")
      run!("bash", "-o", "pipefail", "-c", "git -C #{REPO} archive #{commit} | ssh #{SSH_OPTS.join(" ")} root@#{builder["public_ip"]} 'tar -x -C #{src}'")
      spec.fetch("overlay", []).each do |path|
        run!("bash", "-o", "pipefail", "-c", "git -C #{REPO} show #{amber_commit}:#{path} | ssh #{SSH_OPTS.join(" ")} root@#{builder["public_ip"]} 'cat > #{src}/#{path}'")
      end
      shards = install_shards(spec, commit, builder["public_ip"], src)
      log "#{label} shards: #{shards["installed"].map { |name, version| "#{name} #{version["version"]}" }.join(", ")} (#{shards["source"]})"
      compiler = binary_compiler(plan, spec)
      flags = binary_flags(plan, spec)
      log "building #{label} at #{commit[0, 12]} with #{compiler} #{flags.join(" ")}"
      begin
        ssh!(builder["public_ip"], "BUILD_CODEC=#{plan["codec_runs"] ? "yes" : "no"} bash /opt/amber-bench/harness/remote/build_server.sh #{compiler} '#{flags.join(" ")}' #{label} #{index.zero? ? "yes" : "no"}")
      rescue => error
        # build_server.sh writes the compiler's output to its log files only; bring their ends
        # into the error, so a failed build says why.
        tails = begin
          ssh!(builder["public_ip"], "tail -n 40 /opt/amber-bench/results/build/#{label}/*.log")
        rescue
          "(no build logs)"
        end
        raise "#{error.message}\n#{label} build logs:\n#{tails}"
      end
      $mutex.synchronize { record["binaries"][label] = {"commit" => commit, "overlay" => spec.fetch("overlay", []), "from" => spec["commit"],
                                   "compiler" => compiler, "compiler_lock" => LOCK.dig("compilers", compiler), "build_flags" => flags,
                                   "tls_library" => spec["tls_library"], "note" => spec["note"], "shards" => shards} }
    end
    rsync!("root@#{builder["public_ip"]}:/opt/amber-bench/results/build/", "#{build_dir}/")
    local_bin = File.join(generated, "bin")
    FileUtils.rm_rf(local_bin)
    FileUtils.mkdir_p(local_bin)
    rsync!("root@#{builder["public_ip"]}:/opt/amber-bench/bin/", "#{local_bin}/")
    rsync!("root@#{builder["public_ip"]}:/opt/amber-bench/payloads/", "#{generated}/payloads/")
    rsync!("root@#{builder["public_ip"]}:/opt/amber-bench/tls/", "#{generated}/tls/")
    build_labels = binaries.keys + (plan["h2tools"] ? ["h2tools"] : [])
    binary_sha = build_labels.map { |label| File.read(File.join(build_dir, label, "binaries.sha256")) }.join.lines.to_h { |l| l.split.reverse }
    log "built: #{binary_sha}"

    in_threads(droplets.keys) do |role|
      droplet = droplets[role]
      rsync!("#{local_bin}/", "root@#{droplet["public_ip"]}:/opt/amber-bench/bin/")
      rsync!("#{generated}/payloads/", "root@#{droplet["public_ip"]}:/opt/amber-bench/payloads/")
      rsync!("#{generated}/tls/", "root@#{droplet["public_ip"]}:/opt/amber-bench/tls/")
      sums = ssh!(droplet["public_ip"], "cd /opt/amber-bench/bin && sha256sum #{binary_sha.keys.join(" ")}")
      sums.lines.each { |l| sha, name = l.split; raise "binary hash mismatch on #{role}" unless binary_sha[name] == sha }
      # The HTTP/2 load tools, checked by hash above, unpack to the prefix they were built for.
      ssh!(droplet["public_ip"], "tar -xzf /opt/amber-bench/bin/h2tools.tar.gz -C /opt/amber-bench") if plan["h2tools"] && role.end_with?("loadgen")
    end

    # Targets: the workload server as a systemd service bound to the private address only.
    pairs.each do |k|
      target = droplets["p#{k}-target"]
      loadgen = droplets["p#{k}-loadgen"]
      pub = ssh!(loadgen["public_ip"], "cat /root/.ssh/target_key.pub").strip
      ssh!(target["public_ip"], "grep -qF '#{pub}' /root/.ssh/authorized_keys || echo '#{pub}' >> /root/.ssh/authorized_keys")
      ssh!(loadgen["public_ip"], "ssh -i /root/.ssh/target_key -o BatchMode=yes -o StrictHostKeyChecking=accept-new root@#{target["vpc_ip"]} true")
      # The pair's load generator starts the extra generators' shares of split cells over ssh.
      droplets.select { |role, _| role.start_with?("p#{k}-gen") }.each_value do |generator|
        ssh!(generator["public_ip"], "grep -qF '#{pub}' /root/.ssh/authorized_keys || echo '#{pub}' >> /root/.ssh/authorized_keys")
        ssh!(loadgen["public_ip"], "ssh -i /root/.ssh/target_key -o BatchMode=yes -o StrictHostKeyChecking=accept-new root@#{generator["vpc_ip"]} true")
      end
    end

    # Calibration (PLAN 11a.3): the network path and the generator's headroom, proven per session.
    cal = droplets["calibration"]
    ssh!(cal["public_ip"], "for i in 1 2 3 4; do nohup /opt/amber-bench/bin/calibration_responder #{cal["vpc_ip"]} #{PORT} >/dev/null 2>&1 & done; sleep 1; ss -ltn | grep #{PORT} | head -2")
    pairs.each do |k|
      target = droplets["p#{k}-target"]
      loadgen = droplets["p#{k}-loadgen"]
      dir = File.join(out_dir, "pairs", "pair#{k}")
      FileUtils.mkdir_p(dir)
      ssh!(target["public_ip"], "iperf3 -s -1 -D")
      sleep 1
      File.write(File.join(dir, "iperf3.json"), ssh!(loadgen["public_ip"], "iperf3 -c #{target["vpc_ip"]} -t 10 -J"))
      File.write(File.join(dir, "ping.txt"), ssh!(loadgen["public_ip"], "ping -c 20 -i 0.2 #{target["vpc_ip"]}"))
      ssh!(loadgen["public_ip"], "mkdir -p /opt/amber-bench/results/calibration; head -2 /proc/stat > /opt/amber-bench/results/calibration/proc_stat_before.txt; " \
                              "/usr/local/bin/oha -z 20s -c 16 -m POST -D /opt/amber-bench/payloads/request.json -T application/json --no-tui --output-format json " \
                              "-o /opt/amber-bench/results/calibration/load-c16.json http://#{cal["vpc_ip"]}:#{PORT}/; " \
                              "head -2 /proc/stat > /opt/amber-bench/results/calibration/proc_stat_after.txt; " \
                              "/usr/local/bin/oha -z 20s -c 64 -m POST -D /opt/amber-bench/payloads/request.json -T application/json --no-tui --output-format json " \
                              "-o /opt/amber-bench/results/calibration/load-c64.json http://#{cal["vpc_ip"]}:#{PORT}/")
      rsync!("root@#{loadgen["public_ip"]}:/opt/amber-bench/results/calibration/", "#{dir}/calibration/")
      File.write(File.join(dir, "loadgen-host.txt"), host_facts(loadgen))
      File.write(File.join(dir, "target-host.txt"), host_facts(target))
      c16 = JSON.parse(File.read(File.join(dir, "calibration", "load-c16.json"))).dig("summary", "requestsPerSec").round
      log "pair#{k} calibration: #{c16}/s at 16 connections against the 4-vCPU responder"
    end
    system("doctl", "compute", "droplet", "delete", cal["id"].to_s, "--force")
    cal["destroyed_at"] = Time.now.utc.iso8601
    log "calibration droplet destroyed"

    # AC4: the codec benchmark on each target before its cells, with nothing else running there.
    # Each run is one full pass over the three messages for each chain's build, alternating
    # which chain goes first; /proc/stat before and after each pass records steal.
    if (codec_runs = plan["codec_runs"])
      codec_labels = binaries.keys.select { |label| binary_sha.key?("codec_bench-#{label}") }
      raise "codec_runs is set but no binary built codec_bench" if codec_labels.empty?
      record["codec"] = {"runs" => codec_runs, "labels" => codec_labels}
      in_threads(pairs) do |k|
        target = droplets["p#{k}-target"]
        dir = File.join(out_dir, "codec", "pair#{k}")
        FileUtils.mkdir_p(dir)
        File.write(File.join(dir, "target-processes.txt"), ssh!(target["public_ip"], "uptime; ps -eo pid,pcpu,rss,comm --sort=-pcpu | head -15"))
        codec_runs.times do |run_index|
          (run_index.even? ? codec_labels : codec_labels.reverse).each do |label|
            output = ssh!(target["public_ip"], "head -1 /proc/stat >&2; /opt/amber-bench/bin/codec_bench-#{label} --place=droplet-#{label}; head -1 /proc/stat >&2")
            File.write(File.join(dir, "#{label}-run#{run_index + 1}.jsonl"), output.lines.grep(/\A\{/).join)
            File.write(File.join(dir, "#{label}-run#{run_index + 1}-proc_stat.txt"), output.lines.grep(/\Acpu /).join)
          end
        end
        log "pair#{k} codec runs done"
      end
    end

    # Measured cells, all pairs at once (each pair is its own target and load generator).
    in_threads(pairs) do |k|
      target = droplets["p#{k}-target"]
      loadgen = droplets["p#{k}-loadgen"]
      environment = {
        "card" => card, "session_id" => session_id, "pair" => k, "region" => plan["region"],
        "target" => target, "loadgen" => loadgen, "vpc" => record["vpc"],
        "amber_commit" => amber_commit,
        "binaries" => record["binaries"].to_h do |label, info|
          [label, info.merge("compiler_version" => File.read(File.join(build_dir, label, "compiler-version.txt")).strip,
                             "link_symbol_families" => File.read(File.join(build_dir, label, "link-symbol-families.tsv")),
                             "link_readelf_file" => "build/#{label}/link-readelf.txt",
                             "build_command" => File.read(File.join(build_dir, label, "build-command.txt")).strip,
                             "link_ldd" => File.read(File.join(build_dir, label, "link-ldd.txt")),
                             "link_needed" => File.read(File.join(build_dir, label, "link-needed.txt")),
                             "link_nm_undefined_file" => "build/#{label}/link-nm-undefined.txt")]
        end,
        "binary_sha256" => binary_sha, "tls_certificate_file" => "build/#{binaries.keys.first}/tls-certificate.txt",
        "tools" => LOCK["downloads"].select { |name, _| name == "oha" || name.start_with?("flamegraph") || LOCK.fetch("h2tools", {}).fetch("sources", []).include?(name) },
        "h2tools" => plan["h2tools"] ? LOCK["h2tools"].merge("versions" => File.read(File.join(build_dir, "h2tools", "versions.txt")), "archive_sha256" => binary_sha["h2tools.tar.gz"]) : nil,
        "benchmark_shards" => LOCK["benchmark_shards"],
        "apt_lock" => LOCK["apt"], "image" => LOCK["image"], "prices" => record["prices"],
        "target_host" => File.read(File.join(out_dir, "pairs", "pair#{k}", "target-host.txt")),
        "loadgen_host" => File.read(File.join(out_dir, "pairs", "pair#{k}", "loadgen-host.txt")),
      }
      config = {
        "pair" => k, "target_private" => target["vpc_ip"], "port" => PORT,
        "target_interface" => interface_for(target), "loadgen_interface" => interface_for(loadgen),
        "cells" => plan["cells"].map do |c|
          binary = c.fetch("binary", "head")
          raise "cell names unknown binary #{binary}" unless binaries.key?(binary)
          raise "cell chain #{c["dependency_chain"]} differs from binary #{binary}'s compiler" unless binary_compiler(plan, binaries[binary]) == c["dependency_chain"]
          kind = c.fetch("kind", "throughput")
          raise "cell sets server_env without env_tag, so its name would match its plain twin: #{c.inspect}" if c.key?("server_env") && !c["env_tag"]
          name = cell_name(c, binary, kind)
          # AC3: the cell's key-exchange setting becomes the server's --tls-groups list.
          # D-old cells keep AC1's OpenSSL groups (X25519, P-256): "keeps_library_groups".
          c = c.merge("tls_groups" => plan.fetch("kx_groups").fetch(c["kx"])) if c["kx"] && !c["keeps_library_groups"]
          c.merge("binary" => binary, "kind" => kind, "name" => name)
        end.tap { |list| duplicates = list.map { |c| c["name"] }.group_by(&:itself).select { |_, same| same.size > 1 }.keys; raise "cells share a name: #{duplicates.join(", ")}" unless duplicates.empty? },
        "runs_per_cell" => plan["runs_per_cell"], "warmup_seconds" => plan["warmup_seconds"], "measured_seconds" => plan["measured_seconds"],
        "handshake_seconds" => plan["handshake_seconds"], "profile_seconds" => plan["profile_seconds"],
        "out_dir" => "/opt/amber-bench/results/cells", "environment" => environment,
        "server_arguments" => ["--host=#{target["vpc_ip"]}", "--port=#{PORT}", "--gc-stats=/var/lib/amber-bench/gc.tsv"],
        "tls_arguments" => ["--tls-key=/opt/amber-bench/tls/key.pem", "--tls-cert=/opt/amber-bench/tls/cert.pem"],
        "idle_levels" => plan.fetch("idle_levels", [1_000, 10_000, 50_000]), "idle_pause_seconds" => plan.fetch("idle_pause_seconds", 30), "idle_batch" => plan.fetch("idle_batch", 250),
        "split_generators" => droplets.select { |role, _| role.start_with?("p#{k}-gen") }.sort.map do |role, generator|
          {"role" => role, "vpc_ip" => generator["vpc_ip"], "size" => generator["size"], "droplet_id" => generator["id"],
           "vcpus" => ssh!(generator["public_ip"], "nproc").strip.to_i}
        end,
        "h2tools" => plan["h2tools"] ? true : false, "h2load_groups" => LOCK.dig("h2tools", "h2load_groups"), "h2load_threads" => plan.fetch("h2load_threads", 4),
        "max_concurrent_streams" => plan.fetch("max_concurrent_streams", 256), "full_handshake_clients" => plan.fetch("full_handshake_clients", 16),
      }
      ssh!(loadgen["public_ip"], "cat > /opt/amber-bench/run_config.json <<'EOF'\n#{JSON.pretty_generate(config)}\nEOF")
      log "pair#{k} cells starting"
      begin
        File.write(File.join(out_dir, "session", "run_cells-pair#{k}.log"), ssh!(loadgen["public_ip"], "ruby /opt/amber-bench/harness/remote/run_cells.rb /opt/amber-bench/run_config.json"))
      ensure
        # Whatever happened, bring back what the pair wrote before the droplets are destroyed.
        ssh!(target["public_ip"], "systemctl show amber-bench --property=ActiveState,MainPID,CPUUsageNSec,MemoryCurrent,MemoryPeak,TasksCurrent > /tmp/accounting.txt; journalctl -u amber-bench --no-pager > /tmp/journal.txt")
        # "pcaps_kept": "one per cell" brings back pair 1 run 1's packet sample of each cell, gzipped,
        # and the sha256 of every sample. It runs after the pair's last cell, so it loads no measurement.
        if plan["pcaps_kept"] == "one per cell"
          begin
            ssh!(loadgen["public_ip"], "set -e; cd /opt/amber-bench/results/cells; find . -name sample.pcap -print0 | sort -z | xargs -0 -r sha256sum | sed 's#  \\./#  #' > pcap_manifest-pair#{k}.sha256; " \
                                       "find . -name sample.pcap ! -path '*/pair1-run1/*' -delete; find . -name sample.pcap -exec gzip -9 {} +")
          rescue => e
            log "pair#{k} packet samples kept whole: #{e.message[0, 200]}"
          end
        end
        rsync!("root@#{loadgen["public_ip"]}:/opt/amber-bench/results/cells/", "#{out_dir}/")
        rsync!("root@#{target["public_ip"]}:/tmp/accounting.txt", "#{out_dir}/pairs/pair#{k}/target-service-accounting.txt")
        rsync!("root@#{target["public_ip"]}:/tmp/journal.txt", "#{out_dir}/pairs/pair#{k}/target-service-journal.txt")
        ssh!(target["public_ip"], "journalctl -u amber-bench-profile --no-pager > /tmp/journal-profile.txt; touch /tmp/accounting-measured.txt")
        rsync!("root@#{target["public_ip"]}:/tmp/accounting-measured.txt", "#{out_dir}/pairs/pair#{k}/target-service-accounting-measured.txt")
        rsync!("root@#{target["public_ip"]}:/tmp/journal-profile.txt", "#{out_dir}/pairs/pair#{k}/target-profile-journal.txt")
        log "pair#{k} results fetched"
      end
    end
    record["finished_at"] = Time.now.utc.iso8601
  rescue => e
    record["error"] = "#{e.class}: #{e.message}"
    log "SESSION ERROR #{record["error"][0, 2000]}"
  ensure
    File.write(File.join(out_dir, "session", "host-class-attempts.json"), JSON.pretty_generate(record["host_class_attempts"]) + "\n") rescue log("host class attempts not saved")
    begin
      destroy_everything(out_dir)
    rescue => e
      record["cleanup_error"] = e.message
      log "CLEANUP FAILED, check the DigitalOcean account now: #{e.message}"
    end
    record["destroyed_at"] = Time.now.utc.iso8601
    hours = (Time.parse(record["destroyed_at"]) - started) / 3600.0
    record["droplet_hours"] = record["droplets"].to_h do |role, d|
      ended = d["destroyed_at"] ? Time.parse(d["destroyed_at"]) : Time.parse(record["destroyed_at"])
      [role, ((ended - Time.parse(d["created_at"])) / 3600.0).round(3)]
    end
    record["droplet_costs"] = record["droplets"].to_h do |role, d|
      hourly = record["prices"].dig(d["size"], "hourly_usd").to_f
      [role, {"size" => d["size"], "hours" => record["droplet_hours"][role], "hourly_usd" => hourly, "usd" => (record["droplet_hours"][role] * hourly).round(4)}]
    end
    record["cost_by_size"] = record["droplet_costs"].values.group_by { |c| c["size"] }.to_h do |size, rows|
      [size, {"droplets" => rows.size, "hours" => rows.sum { |r| r["hours"] }.round(3), "usd" => rows.sum { |r| r["usd"] }.round(4)}]
    end
    record["rejected_droplets_cost_usd"] = rejected_droplet_cost(record["rejected_droplets"], record["prices"]).round(4)
    record["estimated_cost_usd"] = (record["droplet_costs"].values.sum { |c| c["usd"] } + record["rejected_droplets_cost_usd"]).round(4)
    record["wall_hours"] = hours.round(3)
    record["timeline"] = $timeline
    File.write(File.join(out_dir, "session", "session.json"), JSON.pretty_generate(record) + "\n")
    log "session record written; estimated cost $#{record["estimated_cost_usd"]}"
  end
  abort "session failed: #{record["error"]}" if record["error"]
  abort "cleanup failed: #{record["cleanup_error"]}" if record["cleanup_error"]
end

# Boots one droplet per role, installs the wanted packages at today's versions, and writes
# their exact versions and index hashes into tools.lock.json.
def resolve(cells_path)
  preflight!
  plan = JSON.parse(File.read(cells_path))
  session_id = "resolve-#{Time.now.utc.strftime("%Y%m%d%H%M")}"
  $scope = session_id # its cleanup removes only its own droplets and VPC
  expiry = (Time.now.utc + 3600).strftime("%Y%m%d%H%M")
  generated = File.join(ENV.fetch("CLAUDE_JOB_DIR", "/tmp") + "/tmp", "round28-generated-#{session_id}")
  render_generated(generated, compilers: []) # resolve installs packages only
  begin
    vpc = create_vpc(session_id, plan.fetch("region"))
    roles = {"loadgen" => plan.fetch("loadgen_size"), "target" => plan.fetch("target_size")}
    found = {}
    in_threads(roles.to_a) do |role, size|
      droplet = create_droplet("#{TAG}-#{session_id}-#{role}-exp#{expiry}", size, plan.fetch("region"), vpc["id"])
      wait_for_ssh(droplet)
      push_harness(droplet, generated)
      out = ssh!(droplet["public_ip"], "bash /opt/amber-bench/harness/remote/apt_pinned.sh resolve /opt/amber-bench/harness/generated #{role}")
      File.write(File.join(ENV.fetch("CLAUDE_JOB_DIR", "/tmp") + "/tmp", "resolve-#{role}.log"), out)
      rows = out.lines.map(&:split).select { |a| a.size == 2 && a[0].include?("=") }.map { |spec, sha| {"spec" => spec, "sha256" => sha} }
      kernel = ssh!(droplet["public_ip"], "uname -r").strip
      $mutex.synchronize { found[role] = rows; LOCK["image"]["kernel"] = kernel }
      log "#{role}: #{rows.size} packages"
    end
    LOCK["apt"] = found
    LOCK["resolved_at"] = Time.now.utc.iso8601
    File.write(LOCK_PATH, JSON.pretty_generate(LOCK) + "\n")
    log "wrote #{LOCK_PATH}"
  ensure
    destroy_everything(nil)
  end
end

# Run as a command; ac5_game.rb requires this file for its machine and cleanup helpers.
if $PROGRAM_NAME == __FILE__
  case ARGV.shift
  when "session"
    cells_path = ARGV.fetch(0)
    alongside_index = ARGV.index("--alongside")
    session(cells_path, alongside_index ? ARGV.fetch(alongside_index + 1).split(",") : [])
  when "resolve" then resolve(ARGV.fetch(0))
  when "cleanup"
    $scope = ARGV[0]
    destroy_everything(nil)
  when "preflight" then preflight!; puts "preflight ok"
  when "check_apt_pins" then exec("/usr/bin/ruby", File.join(HARNESS, "check_apt_pins.rb"), *ARGV)
  else abort File.read(__FILE__).lines[1, 9].join
  end
end
