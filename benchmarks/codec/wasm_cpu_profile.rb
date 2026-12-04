#!/usr/bin/ruby
# AC8 (week relay): a DevTools CPU profile of the codec benchmark's wasm32 build
# in the game kit's pinned headless Chrome. The profiler attaches to the Web
# Worker that runs the module before it starts, samples the whole run, and the
# profile is summed into self time per function, so a build that keeps its
# name section (`wasm-opt -g`) shows Crystal and C function names.
#
#   /usr/bin/ruby benchmarks/codec/wasm_cpu_profile.rb --kit DIR --out DIR --label NAME --wasm FILE
#     [--sample-seconds 0.1] [--samples 3] [--interval-us 200]
#
# Writes into --out: <label>.cpuprofile (open it in DevTools) and
# <label>-self-time.md (the 40 functions with the most self time, with shares).
require "json"
require "fileutils"
require "webrick"

options = { "sample-seconds" => "0.1", "samples" => "3", "interval-us" => "200" }
ARGV.each_slice(2) { |flag, value| options[flag.delete_prefix("--")] = value }
kit_dir = File.expand_path(options.fetch("kit"))
out_dir = File.expand_path(options.fetch("out"))
label = options.fetch("label")
wasm_path = File.expand_path(options.fetch("wasm"))
FileUtils.mkdir_p(out_dir)

require File.join(kit_dir, "tooling", "kit_tooling")
require File.join(kit_dir, "tooling", "chrome_pipe")

# Keeps the session id of every target Chrome attaches to (the worker).
module RememberAttachedTargets
  def list_of_attached_sessions
    @list_of_attached_sessions ||= []
  end

  private def remember_event(message)
    if message["method"] == "Target.attachedToTarget" && message.dig("params", "targetInfo", "type") == "worker"
      list_of_attached_sessions << message.dig("params", "sessionId")
    end
    super
  end
end
ChromePipe.prepend(RememberAttachedTargets)

served_dir = File.join(out_dir, "served-#{label}")
FileUtils.mkdir_p(served_dir)
FileUtils.cp(Dir[File.join(__dir__, "browser", "*.{html,js}")], served_dir)
FileUtils.cp(wasm_path, File.join(served_dir, "codec_bench.wasm"))
server = WEBrick::HTTPServer.new(BindAddress: "127.0.0.1", Port: 0, DocumentRoot: served_dir,
                                 Logger: WEBrick::Log.new(File::NULL), AccessLog: [],
                                 MimeTypes: WEBrick::HTTPUtils::DefaultMimeTypes.merge("js" => "text/javascript", "wasm" => "application/wasm"))
port = server.config[:Port]
server_thread = Thread.new { server.start }
profile = nil
begin
  chrome = ChromePipe.new(width: 800, height: 900, scale: 1, mobile: false, label: "profile-#{label}")
  begin
    chrome.page("Target.setAutoAttach", { autoAttach: true, waitForDebuggerOnStart: true, flatten: true })
    chrome.navigate("http://127.0.0.1:#{port}/index.html?place=chrome-wasm32-#{label}" \
                    "&sample_seconds=#{options["sample-seconds"]}&samples=#{options["samples"]}")
    deadline = Time.now + 30
    chrome.eval("1") while chrome.list_of_attached_sessions.empty? && Time.now < deadline
    worker_session = chrome.list_of_attached_sessions.first or raise "the benchmark worker never attached"
    chrome.command("Profiler.enable", {}, worker_session)
    chrome.command("Profiler.setSamplingInterval", { interval: Integer(options["interval-us"]) }, worker_session)
    chrome.command("Profiler.start", {}, worker_session)
    chrome.command("Runtime.runIfWaitingForDebugger", {}, worker_session)
    chrome.wait_for("window.codecResult && window.codecResult.isDone", timeout: 900)
    result = JSON.parse(chrome.eval("JSON.stringify(window.codecResult)"))
    raise "benchmark failed: #{result["error"]}" if result["isFailed"]
    profile = chrome.command("Profiler.stop", {}, worker_session)["profile"]
    File.write(File.join(out_dir, "#{label}-run.jsonl"), result["listOfLines"].map { |line| JSON.generate(line) + "\n" }.join)
  ensure
    chrome.close
  end
ensure
  server.shutdown
  server_thread.join(5)
end
File.write(File.join(out_dir, "#{label}.cpuprofile"), JSON.generate(profile))

# Self time per function name: each sample counts for the node it landed on.
node_by_id = profile["nodes"].map { |node| [node["id"], node] }.to_h
sample_count_by_id = Hash.new(0)
profile["samples"].each { |id| sample_count_by_id[id] += 1 }
sample_count_by_name = Hash.new(0)
sample_count_by_id.each do |id, count|
  frame = node_by_id[id]["callFrame"]
  sample_count_by_name[frame["functionName"].to_s.empty? ? "(#{frame["url"]})" : frame["functionName"]] += count
end
total = profile["samples"].size.to_f
list_of_rows = sample_count_by_name.sort_by { |_name, count| -count }.first(40)
table = +"| self share | samples | function |\n|---:|---:|---|\n"
list_of_rows.each { |name, count| table << "| #{(100 * count / total).round(2)}% | #{count} | `#{name.gsub("|", "\\|")}` |\n" }
File.write(File.join(out_dir, "#{label}-self-time.md"), "#{label}: #{profile["samples"].size} samples at #{options["interval-us"]} µs\n\n#{table}")
puts table
