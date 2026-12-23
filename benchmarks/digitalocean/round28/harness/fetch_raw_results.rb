#!/usr/bin/ruby
# frozen_string_literal: true

# Puts Round 28's raw results back where the analysis scripts read them.
#
#   /usr/bin/ruby fetch_raw_results.rb                  # from the GitHub release named in raw_results.lock.json
#   /usr/bin/ruby fetch_raw_results.rb --from SOURCE    # another URL, or a file you already have
#
# The archive must have the SHA-256 in raw_results.lock.json, and every file in it the SHA-256 in
# raw_results.sha256.gz. All of that is checked before the first file is written. A file that is already
# in place with the same content stays; one with other content stops the run. Run it again after an
# interruption: it goes on where it stopped.
require "fileutils"
require "net/http"
require "openssl"
require "rubygems/package"
require "tempfile"
require_relative "raw_results"

class FetchRawResults
  MAX_REDIRECTS = 5
  LISTED = 5

  def initialize(source = nil)
    @lock = RawResults.lock
    @source = source || @lock.fetch("url")
    @manifest = RawResults.manifest
  end

  # Returns how many files it wrote; the others were in place already.
  def perform
    with_archive do |path|
      check_archive(path)
      check_contents(path)
      missing = @manifest.keys.reject { |name| in_place?(name) }
      write(path, missing) unless missing.empty?
      missing.size
    end
  end

  private

  def with_archive
    return yield(@source) unless @source.match?(%r{\Ahttps?://})

    Tempfile.create("round28-raw-results") do |file|
      file.binmode
      download(URI(@source), file, MAX_REDIRECTS)
      file.close
      yield file.path
    end
  end

  def download(uri, file, redirects_left)
    location = nil
    Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https") do |http|
      http.request_get(uri.request_uri) do |response|
        case response
        when Net::HTTPSuccess then response.read_body { |part| file.write(part) }
        when Net::HTTPRedirection then location = response["location"]
        else raise RawResults::Error, "HTTP #{response.code} from #{uri}"
        end
      end
    end
    return unless location
    raise RawResults::Error, "more than #{MAX_REDIRECTS} redirects from #{@source}" if redirects_left.zero?

    download(uri.merge(location), file, redirects_left - 1)
  rescue EOFError
    # The connection closed early. The checksum below names the incomplete file.
    nil
  end

  def check_archive(path)
    actual = Digest::SHA256.file(path).hexdigest
    expected = @lock.fetch("sha256")
    return if actual == expected

    raise RawResults::Error, <<~MESSAGE.chomp
      #{@source} is not the archive this checkout names; nothing was written.
        expected SHA-256 #{expected} (#{@lock.fetch("bytes")} bytes)
        actual SHA-256   #{actual} (#{File.size(path)} bytes)
    MESSAGE
  end

  # A second look, for a lock and a manifest that were not made together.
  def check_contents(path)
    found = {}
    each_file(path) { |name, contents| found[name] = Digest::SHA256.hexdigest(contents) }
    return if found == @manifest

    raise RawResults::Error, "the archive and raw_results.sha256.gz disagree; nothing was written." +
                             listed("missing from the archive", @manifest.keys - found.keys) +
                             listed("not in the manifest", found.keys - @manifest.keys) +
                             listed("other content", (found.keys & @manifest.keys).reject { |name| found[name] == @manifest[name] })
  end

  def in_place?(name)
    target = File.join(RawResults::ROUND28, name)
    return false unless File.exist?(target)
    return true if Digest::SHA256.file(target).hexdigest == @manifest.fetch(name)

    raise RawResults::Error, "#{target} differs from the archive; nothing was written. Move or delete it, then run this again."
  end

  # Each file appears under its own name only once it is complete.
  def write(path, names)
    wanted = names.to_h { |name| [name, true] }
    each_file(path) do |name, contents, mode|
      next unless wanted[name]

      target = File.join(RawResults::ROUND28, name)
      FileUtils.mkdir_p(File.dirname(target))
      File.binwrite("#{target}.part", contents)
      File.chmod(mode, "#{target}.part")
      File.rename("#{target}.part", target)
    end
  end

  def each_file(path)
    Zlib::GzipReader.open(path) do |gzip|
      Gem::Package::TarReader.new(gzip).each { |entry| yield entry.full_name, entry.read || "", entry.header.mode }
    end
  end

  def listed(label, names)
    return "" if names.empty?

    more = names.size > LISTED ? ", and #{names.size - LISTED} more" : ""
    "\n  #{label}: #{names.first(LISTED).join(", ")}#{more}"
  end
end

if $PROGRAM_NAME == __FILE__
  usage = "usage: fetch_raw_results.rb [--from URL_OR_FILE]"
  abort usage unless ARGV.empty? || (ARGV.size == 2 && ARGV[0] == "--from")
  begin
    written = FetchRawResults.new(ARGV[1]).perform
    puts "#{written} files written, #{RawResults.lock.fetch("files") - written} already in place"
  rescue RawResults::Error, SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError => error
    abort error.message
  end
end
