#!/usr/bin/ruby
# Checks every apt pin in tools.lock.json against Ubuntu's signed noble indexes, on the laptop,
# before any droplet exists. Ubuntu keeps only the newest build of an updated package in its
# indexes, so a pin can be withdrawn at any time (icu 74.2-1ubuntu3.2 stopped H2F-6's first session
# in setup). A pin passes when noble, noble-updates or noble-security lists that package at that
# version with that SHA256.
#
#   /usr/bin/ruby check_apt_pins.rb            # exit 0: every pin is available; 1: names each pin that is not; 2: not checkable
#   /usr/bin/ruby check_apt_pins.rb --update   # also writes each withdrawn pin's newest version and hash into tools.lock.json
#
# Trust: gpgv checks each suite's InRelease against ubuntu-archive-key-2018.gpg (the Ubuntu Archive
# Automatic Signing Key (2018), fingerprint below, its file checked by sha256); the signed text names
# each Packages.gz by SHA256; the downloaded index must match it. Needs gpgv and curl. Round 28's
# sessions run the same check before they create anything (AptPins.require_available!).
require "json"
require "open3"
require "digest"
require "tmpdir"
require "zlib"

module AptPins
  extend self

  ARCHIVE = "http://archive.ubuntu.com/ubuntu"
  SUITES = %w[noble noble-updates noble-security].freeze
  COMPONENTS = %w[main universe].freeze
  KEYRING = File.join(__dir__, "ubuntu-archive-key-2018.gpg")
  KEYRING_SHA256 = "5ebbeeb474034b1fa7e50abbe6f136e177fc826219e01f314b3623f7b3097e96"
  KEY_FINGERPRINT = "F6ECB3762474EDA9D21B7022871920D1991BC93C"

  class NotCheckable < StandardError; end

  def fetch(url, path)
    out, status = Open3.capture2e("curl", "-fsS", "--retry", "3", "--connect-timeout", "20", "--max-time", "300", "-o", path, url)
    raise NotCheckable, "could not fetch #{url}: #{out.strip}" unless status.success?
    path
  end

  # The text of the InRelease file at PATH that the archive key signed (gpgv's own output, so nothing
  # outside the signature is read). Raises when the signature, the key or the suite is not right.
  def signed_release(path, suite)
    raise NotCheckable, "#{KEYRING} does not match its pinned sha256" unless Digest::SHA256.file(KEYRING).hexdigest == KEYRING_SHA256
    text = Dir.mktmpdir do |dir|
      signed = File.join(dir, "signed.txt")
      begin
        status_lines, errors, status = Open3.capture3("gpgv", "--status-fd", "1", "--keyring", KEYRING, "--output", signed, path)
      rescue Errno::ENOENT
        raise NotCheckable, "gpgv is not installed"
      end
      valid = status_lines.lines.any? { |line| line.start_with?("[GNUPG:] VALIDSIG ") && line.split.last == KEY_FINGERPRINT }
      raise NotCheckable, "#{suite}: InRelease is not signed by Ubuntu's archive key\n#{errors.strip}" unless status.success? && valid
      File.read(signed)
    end
    named = text[/^Suite: (\S+)/, 1]
    raise NotCheckable, "#{suite}: the signed InRelease is for #{named.inspect}" unless named == suite
    text
  end

  # The SHA256 the signed release text gives for the index file NAME.
  def index_sha256(release_text, name)
    section = release_text[/^SHA256:\n((?: .*\n?)+)/, 1].to_s
    section[/^ (\h{64})\s+\d+\s+#{Regexp.escape(name)}$/, 1] or raise NotCheckable, "the signed release lists no #{name}"
  end

  # Adds to INDEX ({package => [{"version", "sha256", "suite"}]}) the paragraphs of a Packages file
  # (any IO) whose package is in NAMES.
  def read_packages(io, names, suite, index)
    package = version = nil
    io.each_line do |line|
      if line.start_with?("Package: ") then package = line[9..-1].strip
      elsif line.start_with?("Version: ") then version = line[9..-1].strip
      elsif line.start_with?("SHA256: ") && names.include?(package)
        (index[package] ||= []) << {"version" => version, "sha256" => line[8..-1].strip, "suite" => suite}
      end
    end
    index
  end

  # {package => entries} for NAMES from every suite and component, each step verified.
  def signed_index(names)
    Dir.mktmpdir do |dir|
      wanted = names.to_h { |name| [name, true] }
      SUITES.each_with_object({}) do |suite, index|
        release = signed_release(fetch("#{ARCHIVE}/dists/#{suite}/InRelease", File.join(dir, "InRelease")), suite)
        puts "#{suite}: InRelease of #{release[/^Date: (.*)$/, 1]}, signature good (#{KEY_FINGERPRINT})"
        COMPONENTS.each do |component|
          sha = index_sha256(release, "#{component}/binary-amd64/Packages.gz")
          path = fetch("#{ARCHIVE}/dists/#{suite}/#{component}/binary-amd64/by-hash/SHA256/#{sha}", File.join(dir, "Packages.gz"))
          raise NotCheckable, "#{suite}/#{component}: Packages.gz does not match the signed SHA256" unless Digest::SHA256.file(path).hexdigest == sha
          Zlib::GzipReader.open(path, external_encoding: "UTF-8") { |io| read_packages(io, wanted, suite, index) }
        end
      end
    end
  end

  # Debian version order (epoch, upstream, revision; "~" before everything, letters before other signs).
  def compare_versions(left, right)
    a, b = [left, right].map do |version|
      epoch, rest = version.include?(":") ? version.split(":", 2) : ["0", version]
      upstream, dash, revision = rest.rpartition("-")
      dash.empty? ? [epoch, rest, "0"] : [epoch, upstream, revision]
    end
    (0..2).each do |part|
      order = compare_version_parts(a[part], b[part])
      return order unless order.zero?
    end
    0
  end

  def compare_version_parts(left, right)
    weight = ->(character) { character == "~" ? -1 : character.nil? ? 0 : character.match?(/[A-Za-z]/) ? character.ord : character.ord + 256 }
    until left.empty? && right.empty?
      left_text, right_text = left[/\A\D*/], right[/\A\D*/]
      [left_text.size, right_text.size].max.times do |index|
        order = weight.(left_text[index]) <=> weight.(right_text[index])
        return order unless order.zero?
      end
      left, right = left[left_text.size..-1], right[right_text.size..-1]
      left_number, right_number = left[/\A\d*/], right[/\A\d*/]
      order = left_number.to_i <=> right_number.to_i
      return order unless order.zero?
      left, right = left[left_number.size..-1], right[right_number.size..-1]
    end
    0
  end

  # One row per pin of APT (tools.lock.json "apt") that INDEX does not carry as pinned: the role, the
  # spec, why, and the newest entry the index has for the package (nil when it has none).
  def unavailable_pins(apt, index)
    apt.flat_map do |role, rows|
      rows.map do |row|
        package, version = row.fetch("spec").split("=", 2)
        entries = index.fetch(package, [])
        same_version = entries.select { |entry| entry["version"] == version }
        next if same_version.any? { |entry| entry["sha256"] == row.fetch("sha256") }
        {"role" => role, "spec" => row["spec"], "sha256" => row["sha256"],
         "reason" => same_version.empty? ? "withdrawn" : "SHA256 differs from the signed index (#{same_version.first["sha256"]})",
         "newest" => entries.max { |a, b| compare_versions(a["version"], b["version"]) }}
      end.compact
    end
  end

  def describe(pin)
    package = pin["spec"].split("=", 2).first
    newest = pin["newest"] ? "the index has #{package}=#{pin["newest"]["version"]} #{pin["newest"]["sha256"]} (#{pin["newest"]["suite"]})" : "the index has no #{package}"
    "#{pin["role"]}: #{pin["spec"]}: #{pin["reason"]}; #{newest}"
  end

  # LOCK_TEXT with each withdrawn pin moved to the index's newest version and hash; every other byte
  # kept. A pin whose hash differs at the same version is never rewritten: that needs a person.
  def updated_lock_text(lock_text, list_of_pins)
    list_of_pins.select { |pin| pin["reason"] == "withdrawn" && pin["newest"] }.inject(lock_text) do |text, pin|
      package = pin["spec"].split("=", 2).first
      text.gsub(/("spec": )#{Regexp.escape(JSON.generate(pin["spec"]))}(,\s*"sha256": )"#{pin["sha256"]}"/) do
        "#{$1}#{JSON.generate("#{package}=#{pin["newest"]["version"]}")}#{$2}\"#{pin["newest"]["sha256"]}\""
      end
    end
  end

  def check(apt)
    unavailable_pins(apt, signed_index(apt.values.flatten.map { |row| row.fetch("spec").split("=", 2).first }.uniq))
  end

  # For a session, before it creates anything: aborts, naming each pin, unless every pin is available.
  def require_available!(apt)
    list_of_pins = check(apt)
    abort "refusing to start: apt pins are not in Ubuntu's signed indexes (check_apt_pins.rb --update):\n#{list_of_pins.map { |pin| describe(pin) }.join("\n")}" unless list_of_pins.empty?
    puts "apt pins: all #{apt.values.sum(&:size)} available"
  rescue NotCheckable => e
    abort "refusing to start: apt pins could not be checked: #{e.message}"
  end
end

if __FILE__ == $PROGRAM_NAME
  abort "usage: check_apt_pins.rb [--update]" unless (ARGV - ["--update"]).empty?
  lock_path = File.join(__dir__, "tools.lock.json")
  lock_text = File.read(lock_path)
  apt = JSON.parse(lock_text).fetch("apt")
  begin
    list_of_pins = AptPins.check(apt)
  rescue AptPins::NotCheckable => e
    warn "apt pins could not be checked: #{e.message}"
    exit 2
  end
  if list_of_pins.empty?
    puts "all #{apt.values.sum(&:size)} apt pins are in Ubuntu's signed indexes (#{apt.map { |role, rows| "#{role} #{rows.size}" }.join(", ")})"
    exit 0
  end
  list_of_pins.each { |pin| puts AptPins.describe(pin) }
  puts "#{list_of_pins.size} of #{apt.values.sum(&:size)} apt pins are not available"
  if ARGV.include?("--update")
    File.write(lock_path, AptPins.updated_lock_text(lock_text, list_of_pins))
    puts "tools.lock.json updated; run this check again, then commit the diff"
  end
  exit 1
end
