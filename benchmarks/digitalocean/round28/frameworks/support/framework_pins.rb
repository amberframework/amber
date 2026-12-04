# frozen_string_literal: true

# Installs what a framework's framework.json pins, failing closed on any hash mismatch.
# framework.json "pins" has the shape of harness/tools.lock.json:
#   "downloads": {"NAME": {"version", "url", "sha256"}}, "apt": [{"spec", "sha256"}]
#
#   ruby framework_pins.rb download FRAMEWORK_JSON NAME DEST   fetch one download, check its sha256
#   ruby framework_pins.rb verify FRAMEWORK_JSON NAME FILE     check a file already on disk against a pin
#   ruby framework_pins.rb apt FRAMEWORK_JSON                  install the apt pins at exact versions, after
#                                                    checking each SHA256 in the signed archive index
#                                                    and the sha256 of each downloaded .deb

require "digest"
require "fileutils"
require "json"
require "open3"

module FrameworkPins
  module_function

  def pins(path)
    JSON.parse(File.read(path)).fetch("pins")
  end

  def fail_closed(message)
    warn "framework_pins.rb: #{message}"
    exit 1
  end

  def verify(path, name, file)
    pin = pins(path).fetch("downloads").fetch(name) { fail_closed("no pin named #{name} in #{path}") }
    got = Digest::SHA256.file(file).hexdigest
    unless got == pin.fetch("sha256")
      FileUtils.rm_f(file)
      fail_closed("sha256 mismatch for #{name}: got #{got} want #{pin["sha256"]}")
    end
    puts "verified #{name} #{got}"
  end

  def download(path, name, destination)
    pin = pins(path).fetch("downloads").fetch(name) { fail_closed("no pin named #{name} in #{path}") }
    FileUtils.mkdir_p(File.dirname(destination))
    _, status = Open3.capture2("curl", "-fsSL", "--retry", "3", "-o", destination, pin.fetch("url"))
    fail_closed("download failed for #{name} from #{pin["url"]}") unless status.success?
    verify(path, name, destination)
  end

  def index_sha256(spec)
    output, = Open3.capture2("apt-cache", "show", spec)
    output[/^SHA256: (\h+)/, 1]
  end

  def apt(path)
    list_of_pins = pins(path).fetch("apt", [])
    return puts("no apt pins") if list_of_pins.empty?

    env = {"DEBIAN_FRONTEND" => "noninteractive"}
    system(env, "apt-get", "update", "-qq") || fail_closed("apt-get update failed")
    list_of_pins.each do |pin|
      got = index_sha256(pin.fetch("spec"))
      fail_closed("apt pin mismatch: #{pin["spec"]} index=#{got.inspect} lock=#{pin["sha256"]}") unless got == pin["sha256"]
    end
    specs = list_of_pins.map { |pin| pin["spec"] }
    system(env, "apt-get", "install", "-y", "-qq", "--no-install-recommends", "--allow-downgrades", "--download-only", *specs) ||
      fail_closed("apt-get download failed")
    list_of_pins.each do |pin|
      name, version = pin["spec"].split("=", 2)
      file_version = version.sub(/\A\d+:/, "").gsub(":", "%3a")
      debs = Dir.glob("/var/cache/apt/archives/#{name}_#{file_version}_*.deb")
      next if debs.empty? && Open3.capture2("dpkg-query", "-W", "-f=${Version}", name).first == version # already installed at the pin

      fail_closed("no downloaded .deb for #{pin["spec"]}") if debs.empty?
      got = Digest::SHA256.file(debs.first).hexdigest
      fail_closed("deb sha256 mismatch: #{pin["spec"]} got #{got} want #{pin["sha256"]}") unless got == pin["sha256"]
    end
    system(env, "apt-get", "install", "-y", "-qq", "--no-install-recommends", "--allow-downgrades", *specs) ||
      fail_closed("apt-get install failed")
    specs.each do |spec|
      name, version = spec.split("=", 2)
      installed, = Open3.capture2("dpkg-query", "-W", "-f=${Version}", name)
      fail_closed("#{name} installed at #{installed}, pin says #{version}") unless installed == version
    end
    puts "apt pinned install ok: #{specs.size} packages"
  end
end

if $PROGRAM_NAME == __FILE__
  command, *arguments = ARGV
  case command
  when "download" then FrameworkPins.download(*arguments)
  when "verify" then FrameworkPins.verify(*arguments)
  when "apt" then FrameworkPins.apt(*arguments)
  else
    warn "usage: framework_pins.rb download|verify|apt FRAMEWORK_JSON [NAME DEST]"
    exit 2
  end
end
