#!/usr/bin/ruby
# Moves a card's packet samples out of the repository into the vault evidence folder, gzipped,
# and writes CARD/pcap_manifest.sha256 ("sha256  relative/path/sample.pcap" per line, sha256 of
# the original capture) so an auditor can match each archived file.
#   /usr/bin/ruby archive_pcaps.rb ../AC0 /path/to/vault/reports/amber-capacity-2026-12-03/AC0/pcaps
require "digest"
require "fileutils"
card_dir = File.expand_path(ARGV.fetch(0))
dest = File.expand_path(ARGV.fetch(1))
manifest = File.join(card_dir, "pcap_manifest.sha256")
lines = File.exist?(manifest) ? File.readlines(manifest) : []
Dir[File.join(card_dir, "**", "sample.pcap")].sort.each do |pcap|
  relative = pcap.sub(card_dir + "/", "")
  sha = Digest::SHA256.file(pcap).hexdigest
  target = File.join(dest, relative + ".gz")
  FileUtils.mkdir_p(File.dirname(target))
  system("gzip", "-9", "-c", pcap, out: target, exception: true)
  lines << "#{sha}  #{relative}\n"
  File.delete(pcap)
end
# The manifest names the archive from "reports/" on (the evidence vault folder), never a local path.
archive_name = dest[%r{(reports/.*)\z}, 1] || File.basename(dest)
File.write(manifest, "# sha256 of each original sample.pcap; gzipped copies live in the evidence vault at #{archive_name}\n" + lines.reject { |l| l.start_with?("#") }.uniq.join)
puts "archived #{lines.size} captures to #{dest}"
