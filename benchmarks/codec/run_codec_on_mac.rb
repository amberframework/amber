#!/usr/bin/ruby
# AC4 client-side cells on one Mac (PLAN section 7, run on m4-mini-02 through cluster-pool):
# the native macOS arm64 build of cbor_json_codec_bench.cr, and the same program built
# with the Amber game kit's wasm recipe and run in the kit's pinned Chrome for Testing,
# headless (plus the browser's own JSON on the same texts).
#
#   /usr/bin/ruby benchmarks/codec/run_codec_on_mac.rb --kit DIR --kit-commit SHA --out DIR [--runs 3]
#     [--native-runs N] [--browser-runs N]   (each defaults to --runs)
#     [--crystal CMD] [--card ID]   (the compiler that builds both programs, default crystal-alpha;
#                                    the card named in environment.json, default AC4)
#
# --crystal lets a card measure a compiler built from a branch before it is released: the
# kit's toolchain check still runs against the pinned toolchain, and environment.json
# records the compiler's own --version line beside it.
#
# --kit is a checkout (or `git archive`) of amberframework/amber_game_kit at --kit-commit;
# its tooling/ supplies the toolchain check, the wasm build environment and the Chrome
# client. Writes into --out: environment.json, build/ (commands, logs, sha256s),
# native-run<n>.jsonl, browser-run<n>.jsonl.
require "json"
require "open3"
require "fileutils"
require "digest"
require "time"
require "webrick"

AMBER_ROOT = File.expand_path("../..", __dir__)
BENCH_ENTRY = "benchmarks/codec/cbor_json_codec_bench.cr"
BROWSER_DIR = File.join(__dir__, "browser")

options = { "runs" => 3 }
ARGV.each_slice(2) { |flag, value| options[flag.delete_prefix("--")] = value }
kit_dir = File.expand_path(options.fetch("kit"))
kit_commit = options.fetch("kit-commit")
out_dir = File.expand_path(options.fetch("out"))
run_count = Integer(options["runs"])
native_run_count = Integer(options["native-runs"] || run_count)
browser_run_count = Integer(options["browser-runs"] || run_count)
crystal_command = options["crystal"] || "crystal-alpha"
card_name = options["card"] || "AC4"
FileUtils.mkdir_p(File.join(out_dir, "build"))

require File.join(kit_dir, "tooling", "kit_tooling")
require File.join(kit_dir, "tooling", "build_wasm") # spill_pointers_in?
require File.join(kit_dir, "tooling", "chrome_pipe")

def run_logged!(env, list_of_words, log_path, chdir: AMBER_ROOT)
  output, status = Open3.capture2e(env, *list_of_words, chdir: chdir)
  File.write(log_path, "$ #{list_of_words.join(" ")}\n#{output}")
  raise "failed (#{status.exitstatus}): #{list_of_words.join(" ")}\n#{output[-3000..] || output}" unless status.success?
  output
end

def first_line(*list_of_words)
  output, = Open3.capture2e(*list_of_words)
  output.lines.first.to_s.strip
end

build_dir = File.join(out_dir, "build")
toolchain_lock = AmberGameKit::Tooling.toolchain_lock
toolchain_dir = AmberGameKit::Tooling.default_toolchain_dir(toolchain_lock)

# 1. The kit's own toolchain check: crystal-alpha, wasm-opt, wasm-ld, Chrome for Testing,
#    each against the kit's toolchain.lock.json. Any mismatch stops the run.
run_logged!({}, ["/usr/bin/ruby", File.join(kit_dir, "tooling", "verify_toolchain.rb"), "--game-root", File.join(kit_dir, "sample_game")],
            File.join(build_dir, "verify_toolchain.log"), chdir: kit_dir)

# 2. Native macOS arm64 build, release, the compiler's default CPU for the target.
native_bin = File.join(build_dir, "codec_bench-macos-arm64")
native_command = [crystal_command, "build", "--release", BENCH_ENTRY, "-o", native_bin]
run_logged!({}, native_command, File.join(build_dir, "native-build.log"))

# 3. wasm32 build with the kit's recipe (build_wasm.rb): its environment, its flags, and its
#    --spill-pointers guard. The program exports only _start and memory.
wasm_file = File.join(BROWSER_DIR, "codec_bench.wasm")
FileUtils.rm_f(wasm_file)
wasm_command = [crystal_command, "build", BENCH_ENTRY, "-o", wasm_file, "--target", "wasm32-wasi", "-Dwithout_iconv",
                "-Dwithout_openssl", "-Dwithout_mt", "--release", "--verbose"]
wasm_output = run_logged!(AmberGameKit::Tooling.wasm_build_env(toolchain_dir), wasm_command, File.join(build_dir, "wasm-build.log"))
unless AmberGameKit::Tooling.spill_pointers_in?(wasm_output)
  FileUtils.rm_f(wasm_file)
  raise "the wasm build ran wasm-opt without --spill-pointers; refusing to measure it"
end
FileUtils.cp(wasm_file, File.join(build_dir, "codec_bench.wasm"))

sha256_by_file = { "codec_bench-macos-arm64" => Digest::SHA256.file(native_bin).hexdigest,
                   "codec_bench.wasm" => Digest::SHA256.file(wasm_file).hexdigest }
File.write(File.join(build_dir, "binaries.sha256"), sha256_by_file.map { |name, sha| "#{sha}  #{name}\n" }.join)

environment = {
  "card" => card_name,
  "recorded_at" => Time.now.utc.iso8601,
  "amber_commit" => first_line("git", "-C", AMBER_ROOT, "rev-parse", "HEAD").then { |sha| sha.match?(/\A\h{40}\z/) ? sha : File.read(File.join(AMBER_ROOT, "AMBER_COMMIT")).strip },
  "kit_commit" => kit_commit,
  "host" => {
    "hostname" => first_line("hostname", "-s"),
    "model" => first_line("sysctl", "-n", "hw.model"),
    "cpu" => first_line("sysctl", "-n", "machdep.cpu.brand_string"),
    "logical_cpus" => first_line("sysctl", "-n", "hw.ncpu"),
    "memory_bytes" => first_line("sysctl", "-n", "hw.memsize"),
    "macos" => first_line("sw_vers", "-productVersion"),
    "load_average_at_start" => first_line("sysctl", "-n", "vm.loadavg"),
  },
  "crystal_alpha_version" => `crystal-alpha --version`.strip,
  "crystal_command" => crystal_command,
  "crystal_command_version" => Open3.capture2e(crystal_command, "--version").first.strip,
  "native_build_command" => native_command.join(" "),
  "wasm_build_command" => wasm_command.join(" "),
  "wasm_build_env" => AmberGameKit::Tooling.wasm_build_env(toolchain_dir),
  "toolchain_lock" => toolchain_lock,
  "toolchain_receipt" => JSON.parse(File.read(File.join(toolchain_dir, "toolchain_receipt.json"))),
  "chrome" => ChromePipe.version_line_of(ChromePipe.chrome_binary),
  "chrome_flags" => "--headless=new (ChromePipe defaults, desktop profile 800x900, no CPU throttling)",
  "binary_sha256" => sha256_by_file,
  "runs" => run_count,
}
File.write(File.join(out_dir, "environment.json"), JSON.pretty_generate(environment) + "\n")

# 4. Native runs.
native_run_count.times do |index|
  output = run_logged!({}, [native_bin, "--place=macos-arm64-native"], File.join(build_dir, "native-run#{index + 1}.log"))
  File.write(File.join(out_dir, "native-run#{index + 1}.jsonl"), output.lines.grep(/\A\{/).join)
end

# 5. Browser runs: a fresh headless Chrome per run, the page served from 127.0.0.1.
server = WEBrick::HTTPServer.new(BindAddress: "127.0.0.1", Port: 0, DocumentRoot: BROWSER_DIR,
                                 Logger: WEBrick::Log.new(File::NULL), AccessLog: [],
                                 MimeTypes: WEBrick::HTTPUtils::DefaultMimeTypes.merge("js" => "text/javascript", "wasm" => "application/wasm"))
port = server.config[:Port]
server_thread = Thread.new { server.start }
begin
  browser_run_count.times do |index|
    chrome = ChromePipe.new(width: 800, height: 900, scale: 1, mobile: false, label: "codec")
    begin
      chrome.navigate("http://127.0.0.1:#{port}/index.html?place=chrome-wasm32")
      chrome.wait_for("window.codecResult && window.codecResult.isDone", timeout: 900)
      result = JSON.parse(chrome.eval("JSON.stringify(window.codecResult)"))
      File.write(File.join(build_dir, "browser-run#{index + 1}-stderr.txt"), result["listOfStderr"].join)
      File.write(File.join(build_dir, "browser-run#{index + 1}-console.txt"), chrome.console_lines.join("\n"))
      raise "browser run #{index + 1} failed: #{result["error"]}\n#{result["listOfStderr"].join[-3000..] || result["listOfStderr"].join}" if result["isFailed"]
      File.write(File.join(out_dir, "browser-run#{index + 1}.jsonl"), result["listOfLines"].map { |line| JSON.generate(line) + "\n" }.join)
    ensure
      chrome.close
    end
  end
ensure
  server.shutdown
  server_thread.join(5)
end
puts "AC4 mac cells written to #{out_dir}"
