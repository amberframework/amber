#!/usr/bin/ruby
# One-target live check of host_class_gate.rb: one $4 droplet in its own VPC, tagged amber-capacity
# and amber-capacity-<scope>, through the session's own create_droplet_on_host_class (the gate of
# CELLS, max_attempts lowered to MAX_ATTEMPTS so a slow host shows one real replacement), then
# save_target_journals as the session's ensure step runs it, then destroy_everything.
# doctl listings of the whole account go to OUT/cleanup/doctl-account-{before,after}.txt.
# Usage (from round28/): /usr/bin/ruby harness/smoke/check_host_class_gate.rb harness cells/AC11-final4.json AC11/<folder> [MAX_ATTEMPTS]
harness = File.expand_path(ARGV.fetch(0))
require File.join(harness, "round28")
require File.join(harness, "host_class_gate")
plan = JSON.parse(File.read(File.join(harness, ARGV.fetch(1))))
out_dir = File.expand_path(ARGV.fetch(2))
gate = host_class_gate(plan).merge("max_attempts" => Integer(ARGV[3] || 2))
$scope = "ac11f4check-#{Time.now.utc.strftime("%Y%m%d%H%M")}"
abort "#{out_dir} exists" if File.exist?(out_dir)
FileUtils.mkdir_p(File.join(out_dir, "cleanup"))
account = lambda do
  "checked_at #{Time.now.utc.iso8601}\n$ doctl compute droplet list --format ID,Name,Status,Tags\n" \
  "#{run!("doctl", "compute", "droplet", "list", "--format", "ID,Name,Status,Tags")}\n" \
  "$ doctl vpcs list (names starting #{TAG})\n#{doctl_json("vpcs", "list").select { |vpc| vpc["name"].start_with?(TAG) }.map { |vpc| vpc["name"] }.join("\n")}\n"
end
File.write(File.join(out_dir, "cleanup", "doctl-account-before.txt"), account.call)
record = {"scope" => $scope, "gate" => gate, "started_at" => Time.now.utc.iso8601, "host_class_attempts" => [], "rejected_droplets" => []}
begin
  vpc = create_vpc($scope, plan.fetch("region"))
  expiry = (Time.now.utc + 3600).strftime("%Y%m%d%H%M")
  droplet = create_droplet_on_host_class("p1-target", "#{TAG}-#{$scope}-p1-target-exp#{expiry}", plan.fetch("target_size"), plan.fetch("region"), vpc["id"],
                                         gate, record["host_class_attempts"], record["rejected_droplets"])
  record["accepted"] = droplet
  record["gate_passed_at"] = Time.now.utc.iso8601
  File.write(File.join(out_dir, "target-host.txt"), host_facts(droplet))
rescue => e
  record["error"] = "#{e.class}: #{e.message}"
  log "GATE ERROR #{record["error"]}"
ensure
  # As ac5_session's ensure step: journals first, then destruction.
  live = {}
  live["p1-target"] = record["accepted"] if record["accepted"]
  record["target_journals"] = save_target_journals(live, out_dir)
  destroy_everything(out_dir)
  record["destroyed_at"] = Time.now.utc.iso8601
  File.write(File.join(out_dir, "cleanup", "doctl-account-after.txt"), account.call)
  File.write(File.join(out_dir, "host-class-check.json"), JSON.pretty_generate(record.merge("timeline" => $timeline)) + "\n")
end
puts JSON.pretty_generate(record["host_class_attempts"])
puts record["error"] ? "gate failed: #{record["error"]}" : "gate passed: droplet #{record["accepted"]["id"]} BogoMIPS #{record["accepted"]["bogomips"]}"
