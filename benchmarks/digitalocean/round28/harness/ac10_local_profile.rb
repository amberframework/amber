# Card AC10 local check (macOS or Linux): builds the benchmark server with the memory census and
# the local holder, then for plain HTTP and Beryl TLS takes a census at 0 and at COUNT held
# idle connections. Writes census-<transport>.jsonl into OUT.
#
#   /usr/bin/ruby ac10_local_profile.rb OUT [COUNT]
require "fileutils"
require "json"

out = File.expand_path(ARGV[0] || abort("usage: ac10_local_profile.rb OUT [COUNT]"))
count = (ARGV[1] || 1000).to_i
root = File.expand_path("../../../..", __dir__)
FileUtils.mkdir_p(out)
Dir.chdir(root)
compiler = ENV.fetch("CRYSTAL", "crystal-alpha")
build = lambda do |source, binary, flags|
  next if File.exist?(binary) && ENV["REBUILD"].nil?
  system(compiler, "build", "--release", *flags, source, "-o", binary) or abort("build of #{source} failed")
end
build.call("benchmarks/schema_contract_http_server.cr", "#{out}/server",
  ["-Dbenchmark_tls_beryl", "-Dbenchmark_memory_census", "-Dbenchmark_diagnostics"])
build.call("benchmarks/digitalocean/round28/harness/ac10_local_holder.cr", "#{out}/holder", [])
unless File.exist?("#{out}/cert.pem")
  system("openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout #{out}/key.pem " \
         "-out #{out}/cert.pem -days 2 -subj /CN=localhost 2>/dev/null") or abort("certificate failed")
end

def census(pid, path, label)
  File.write("#{path}.label", label)
  before = File.exist?(path) ? File.readlines(path).size : 0
  Process.kill("USR2", pid)
  60.times do
    sleep 0.5
    return if File.exist?(path) && File.readlines(path).size > before
  end
  abort("no census for #{label}")
end

[["plain", 41_031], ["tls", 41_032]].each do |transport, port|
  path = "#{out}/census-#{transport}.jsonl"
  FileUtils.rm_f(path)
  arguments = ["--host=127.0.0.1", "--port=#{port}", "--memory-census=#{path}"]
  arguments += ["--tls-key=#{out}/key.pem", "--tls-cert=#{out}/cert.pem"] if transport == "tls"
  server = Process.spawn("#{out}/server", *arguments, out: "#{out}/server-#{transport}.log", err: [:child, :out])
  sleep 3
  # Warm the server with a few connections first, as the harness warms it, then settle.
  warm_reader, warm_writer = IO.pipe
  warm = Process.spawn("#{out}/holder", "127.0.0.1", port.to_s, "16", transport, in: warm_reader, out: File::NULL)
  sleep 3
  warm_writer.puts; warm_writer.close; Process.wait(warm)
  sleep 5
  census(server, path, "level 0")
  reader, writer = IO.pipe
  holder_out = "#{out}/holder-#{transport}.log"
  holder = Process.spawn("#{out}/holder", "127.0.0.1", port.to_s, count.to_s, transport, in: reader, out: holder_out, err: [:child, :out])
  600.times { break if File.read(holder_out).include?("HELD"); sleep 0.5 }
  sleep 10
  census(server, path, "held #{count}")
  rss = `ps -o rss= -p #{server}`.strip
  File.write("#{out}/rss-#{transport}.txt", "#{rss}\n")
  writer.puts; writer.close; Process.wait(holder)
  Process.kill("TERM", server)
  Process.wait(server)
end
puts "done: #{out}"
