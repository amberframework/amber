#!/usr/bin/ruby
# Laptop check of check_apt_pins.rb, offline: the signature check on Ubuntu's noble-security InRelease
# of 2026-12-08 (test/fixtures), and the pin rule on H2F-6's withdrawal (icu 74.2-1ubuntu3.2 replaced
# by 3.3). Needs gpgv.
#   /usr/bin/ruby test/check_apt_pin_rule.rb
require "stringio"
require_relative "../round28"

$failures = []
def check(label, actual, expected)
  if actual == expected
    puts "ok    #{label}: #{actual.inspect}"
  else
    puts "FAIL  #{label}: got #{actual.inspect}, want #{expected.inspect}"
    $failures << label
  end
end

def error_from
  yield
  nil
rescue AptPins::NotCheckable => e
  e.message.lines.first.strip
end

# --- the signed index --------------------------------------------------------------------------
recorded = File.join(__dir__, "fixtures", "noble-security-20261208.InRelease")
release = AptPins.signed_release(recorded, "noble-security")
check("the recorded InRelease passes gpgv", release[/^Date: (.*)$/, 1], "Tue, 08 Dec 2026  3:43:06 UTC")
check("its SHA256 section names main's Packages.xz", AptPins.index_sha256(release, "main/binary-amd64/Packages.xz"), "48dd1e95cecb417d34b936fcb2990bc626b1e4dbedaf5b5cb5dd7b2522c76f5d")
check("an index the release does not list", error_from { AptPins.index_sha256(release, "main/binary-amd64/Nothing.gz") }, "the signed release lists no main/binary-amd64/Nothing.gz")
check("an InRelease of another suite is refused", error_from { AptPins.signed_release(recorded, "noble-updates") }, "noble-updates: the signed InRelease is for \"noble-security\"")
Dir.mktmpdir do |dir|
  changed = File.join(dir, "InRelease")
  File.binwrite(changed, File.binread(recorded).sub("48dd1e95", "48dd1e96"))
  check("one changed digit is refused", error_from { AptPins.signed_release(changed, "noble-security") }, "noble-security: InRelease is not signed by Ubuntu's archive key")
  File.binwrite(changed, "Suite: noble-security\nSHA256:\n")
  check("an unsigned file is refused", error_from { AptPins.signed_release(changed, "noble-security") }, "noble-security: InRelease is not signed by Ubuntu's archive key")
end

# --- the rule, on H2F-6's withdrawn icu pins ----------------------------------------------------
icu = LOCK.fetch("apt").fetch("loadgen").find { |row| row["spec"].start_with?("libicu74=") }
packages = "Package: libicu74\nArchitecture: amd64\nVersion: #{icu["spec"].split("=", 2).last}\nDescription: x\nSHA256: #{icu["sha256"]}\n\n" \
           "Package: other\nVersion: 1\nSHA256: #{"0" * 64}\n"
index = AptPins.read_packages(StringIO.new(packages), {"libicu74" => true}, "noble-security", {})
check("only the wanted package is read", index.keys, ["libicu74"])
check("today's pin is available", AptPins.unavailable_pins({"loadgen" => [icu]}, index), [])
old = {"spec" => "libicu74=74.2-1ubuntu3.2", "sha256" => "a" * 64}
withdrawn = AptPins.unavailable_pins({"loadgen" => [icu, old], "target" => []}, index)
check("H2F-6's 3.2 pin is withdrawn", withdrawn.map { |pin| pin.values_at("role", "spec", "reason") }, [["loadgen", "libicu74=74.2-1ubuntu3.2", "withdrawn"]])
check("the message names the pin and its replacement", AptPins.describe(withdrawn.first),
      "loadgen: libicu74=74.2-1ubuntu3.2: withdrawn; the index has #{icu["spec"]} #{icu["sha256"]} (noble-security)")
lock_text = JSON.pretty_generate("apt" => {"loadgen" => [old]}, "other" => "libicu74=74.2-1ubuntu3.2") + "\n"
check("--update moves version and hash, and only in the pin", JSON.parse(AptPins.updated_lock_text(lock_text, withdrawn)),
      {"apt" => {"loadgen" => [icu]}, "other" => "libicu74=74.2-1ubuntu3.2"})
changed_hash = AptPins.unavailable_pins({"loadgen" => [icu.merge("sha256" => "b" * 64)]}, index)
check("another hash at the same version is named, never rewritten",
      [changed_hash.first["reason"], AptPins.updated_lock_text("same", changed_hash)], ["SHA256 differs from the signed index (#{icu["sha256"]})", "same"])
check("a package gone from the index", AptPins.describe(AptPins.unavailable_pins({"target" => [{"spec" => "gone=1", "sha256" => "c" * 64}]}, index).first), "target: gone=1: withdrawn; the index has no gone")
[["74.2-1ubuntu3.3", "74.2-1ubuntu3.2", 1], ["2.42-4ubuntu2.9", "2.42-4ubuntu2.11", -1], ["1:8.2.6-1build1", "9.0-1", 1], ["1.0~rc1-1", "1.0-1", -1], ["1.0-1", "1.0-1", 0], ["1.0a-1", "1.0+b-1", -1]].each do |left, right, order|
  check("version order #{left} <=> #{right}", AptPins.compare_versions(left, right), order)
end

# --- a cells file waiting for its commit stops every session before anything is fetched or created --
cells_path = File.join(HARNESS, "cells", "H2F-7-single-stream.json")
output, status = Open3.capture2e({"PATH" => "/usr/bin:/bin"}, "/usr/bin/ruby", File.join(HARNESS, "round28.rb"), "session", cells_path, "/nonexistent")
check("H2F-7-single-stream.json stops until filled in", [status.exitstatus, output.lines.first.strip, output.lines.drop(1).map { |line| line.split(":").first.strip }],
      [1, "refusing to start: fill in these values of #{cells_path} and commit it first:", ["binaries.after.commit", "binaries.after.shards"]])

puts
puts $failures.empty? ? "all apt pin checks passed" : "#{$failures.size} FAILED: #{$failures.join("; ")}"
exit($failures.empty? ? 0 : 1)
