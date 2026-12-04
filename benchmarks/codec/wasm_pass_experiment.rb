#!/usr/bin/ruby
# AC8 (week relay): what each step of crystal-alpha's wasm32 post-link pipeline
# costs the codec program. Builds cbor_json_codec_bench.cr once with the game
# kit's wasm recipe, keeps the module as wasm-ld linked it (before any wasm-opt
# pass), runs that same module through each pipeline variant, and times every
# variant in the kit's pinned headless Chrome beside a native run.
#
#   /usr/bin/ruby benchmarks/codec/wasm_pass_experiment.rb --kit DIR --out DIR
#     [--variants base,no_asyncify,...] [--sample-seconds 0.1] [--samples 5] [--runs 1]
#     [--profile base,optimized_runtime_removed]   (CPU profiles of these, built with names kept)
#
# Writes into --out: build/ (logs, the linked module, every variant), variants.json,
# native-run<n>.jsonl, <variant>-run<n>.jsonl and variants_table.md.
require "json"
require "open3"
require "fileutils"
require "digest"
require "time"
require "webrick"

AMBER_ROOT = File.expand_path("../..", __dir__)
BENCH_ENTRY = "benchmarks/codec/cbor_json_codec_bench.cr"
BROWSER_DIR = File.join(__dir__, "browser")

options = { "sample-seconds" => "0.1", "samples" => "5", "runs" => "1" }
ARGV.each_slice(2) { |flag, value| options[flag.delete_prefix("--")] = value }
kit_dir = File.expand_path(options.fetch("kit"))
out_dir = File.expand_path(options.fetch("out"))
build_dir = File.join(out_dir, "build")
FileUtils.mkdir_p(build_dir)

require File.join(kit_dir, "tooling", "kit_tooling")
require File.join(kit_dir, "tooling", "chrome_pipe")

ASYNCIFY = "--asyncify --pass-arg=asyncify-removelist@_start --pass-arg=asyncify-imports@env.crystal_asyncify_switch".freeze
# The C runtime functions whose indirect calls made asyncify instrument every
# function that allocates: Boehm GC (collection hooks, finalizers) and wasi-libc
# exit and stdio. None of them can reach a fiber switch.
C_RUNTIME = "GC_*,alloc_mark_stack,block_unmap_inner,__funcs_on_exit,__stdio_exit,__uflow,__toread,__fwritex,fwrite,vfprintf".freeze
ASYNCIFY_GC_ONLY = "--asyncify --pass-arg=asyncify-removelist@_start,GC_* --pass-arg=asyncify-imports@env.crystal_asyncify_switch".freeze
ASYNCIFY_RUNTIME = "--asyncify --pass-arg=asyncify-removelist@_start,#{C_RUNTIME} --pass-arg=asyncify-imports@env.crystal_asyncify_switch".freeze

# Each variant is the list of wasm-opt steps run on the linked module, in order;
# :merge stands for the compiler's wasm-merge of asyncify_helper.wasm. "base" is
# what crystal-alpha 1.22.3-incremental-8 runs for `--release`. "no_asyncify" and
# "neither" trap in the codec program (it needs the fiber layer at startup), so
# the default list of variants leaves them out; name them with --variants.
STEPS_BY_VARIANT_NAME = {
  "base" => ["--spill-pointers #{ASYNCIFY}", :merge, "--translate-to-exnref", "-O3"],
  "no_spill" => [ASYNCIFY, :merge, "--translate-to-exnref", "-O3"],
  "no_asyncify" => ["--spill-pointers", "--translate-to-exnref", "-O3"],
  "neither" => ["--translate-to-exnref", "-O3"],
  "asyncify_optimized" => ["-O3 --spill-pointers #{ASYNCIFY}", :merge, "--translate-to-exnref", "-O3"],
  "asyncify_ignore_indirect" => ["--spill-pointers #{ASYNCIFY} --pass-arg=asyncify-ignore-indirect", :merge, "--translate-to-exnref", "-O3"],
  "runtime_removed" => ["--spill-pointers #{ASYNCIFY_RUNTIME}", :merge, "--translate-to-exnref", "-O3"],
  "optimized_gc_removed" => ["-O3 --spill-pointers #{ASYNCIFY_GC_ONLY}", :merge, "--translate-to-exnref", "-O3"],
  "optimized_runtime_removed" => ["-O3 --spill-pointers #{ASYNCIFY_RUNTIME}", :merge, "--translate-to-exnref", "-O3"],
  "runtime_removed_level" => ["--spill-pointers --optimize-level=3 --shrink-level=0 #{ASYNCIFY_RUNTIME}", :merge, "--translate-to-exnref", "-O3"],
  "spill_then_optimized_runtime_removed" => ["--spill-pointers -O3 #{ASYNCIFY_RUNTIME}", :merge, "--translate-to-exnref", "-O3"],
  "optimized_ignore_indirect" => ["-O3 --spill-pointers #{ASYNCIFY} --pass-arg=asyncify-ignore-indirect", :merge, "--translate-to-exnref", "-O3"],
}.freeze

def run_logged!(env, list_of_words, log_path, chdir: AMBER_ROOT)
  output, status = Open3.capture2e(env, *list_of_words, chdir: chdir)
  File.open(log_path, "a") { |file| file.write("$ #{list_of_words.join(" ")}\n#{output}") }
  raise "failed (#{status.exitstatus}): #{list_of_words.join(" ")}\n#{output[-3000..-1] || output}" unless status.success?
  output
end

toolchain_dir = AmberGameKit::Tooling.default_toolchain_dir(AmberGameKit::Tooling.toolchain_lock)
build_env = AmberGameKit::Tooling.wasm_build_env(toolchain_dir)
binaryen_bin = File.join(toolchain_dir, "binaryen", "bin")
wasm_opt = File.join(binaryen_bin, "wasm-opt")
wasm_merge = File.join(binaryen_bin, "wasm-merge")
list_of_crystal_paths = Open3.capture2e("crystal-alpha", "env", "CRYSTAL_PATH").first.strip.split(":")
helper_dir = list_of_crystal_paths.find { |path| File.exist?(File.join(path, "crystal", "asyncify_helper.wasm")) }
raise "asyncify_helper.wasm not found on #{list_of_crystal_paths.inspect}" unless helper_dir
helper_wasm = File.join(helper_dir, "crystal", "asyncify_helper.wasm")

# 1. The kit's toolchain check, then the wasm build with a wasm-opt stand-in
#    first on the PATH that keeps a copy of the module it is handed first.
run_logged!({}, ["/usr/bin/ruby", File.join(kit_dir, "tooling", "verify_toolchain.rb"), "--game-root", File.join(kit_dir, "sample_game")],
            File.join(build_dir, "verify_toolchain.log"), chdir: kit_dir)
shim_dir = File.join(build_dir, "shim")
FileUtils.mkdir_p(shim_dir)
linked_wasm = File.join(build_dir, "linked.wasm")
FileUtils.rm_f(linked_wasm) # the stand-in keeps the first module it sees, so start without one
File.write(File.join(shim_dir, "wasm-opt"), <<~RUBY)
  #!/usr/bin/ruby
  require "fileutils"
  FileUtils.cp(ARGV[0], #{linked_wasm.inspect}) unless File.exist?(#{linked_wasm.inspect})
  exec(#{wasm_opt.inspect}, *ARGV)
RUBY
File.chmod(0o755, File.join(shim_dir, "wasm-opt"))
compiler_wasm = File.join(build_dir, "compiler_output.wasm")
run_logged!(build_env.merge("PATH" => "#{shim_dir}:#{build_env["PATH"]}"),
            ["crystal-alpha", "build", BENCH_ENTRY, "-o", compiler_wasm, "--target", "wasm32-wasi", "-Dwithout_iconv",
             "-Dwithout_openssl", "-Dwithout_mt", "--release", "--verbose"], File.join(build_dir, "wasm-build.log"))
native_bin = File.join(build_dir, "codec_bench-macos-arm64")
run_logged!({}, ["crystal-alpha", "build", "--release", BENCH_ENTRY, "-o", native_bin], File.join(build_dir, "native-build.log"))

# 2. Every variant from the same linked module. A profiled variant is built a
#    second time with `-g` on every step, so its profile carries function names.
build_variant = lambda do |name, path, list_of_name_flags|
  FileUtils.cp(linked_wasm, path)
  log = path.sub(/\.wasm\z/, "-passes.log")
  STEPS_BY_VARIANT_NAME.fetch(name).each do |step|
    if step == :merge
      run_logged!(build_env, [wasm_merge, path, "crystal_main", helper_wasm, "env", "-o", path, "--all-features", *list_of_name_flags], log)
    else
      run_logged!(build_env, [wasm_opt, path, "-o", path, *step.split, "--all-features", *list_of_name_flags], log)
    end
  end
end
list_of_default_names = STEPS_BY_VARIANT_NAME.keys - %w[no_asyncify neither]
list_of_variant_names = (options["variants"] || list_of_default_names.join(",")).split(",")
record_by_variant_name = {}
list_of_variant_names.each do |name|
  path = File.join(build_dir, "#{name}.wasm")
  build_variant.call(name, path, [])
  record_by_variant_name[name] = { "steps" => STEPS_BY_VARIANT_NAME.fetch(name).map(&:to_s), "bytes" => File.size(path), "sha256" => Digest::SHA256.file(path).hexdigest }
end
record_by_variant_name["compiler_output"] = { "bytes" => File.size(compiler_wasm), "sha256" => Digest::SHA256.file(compiler_wasm).hexdigest }
if record_by_variant_name["base"] && record_by_variant_name["base"]["sha256"] != record_by_variant_name["compiler_output"]["sha256"]
  raise "the base variant differs from the compiler's own output: the experiment would not start from what the compiler ships"
end
File.write(File.join(out_dir, "variants.json"), JSON.pretty_generate(
  "recorded_at" => Time.now.utc.iso8601, "crystal_alpha_version" => `crystal-alpha --version`.strip,
  "wasm_opt_version" => `#{wasm_opt} --version`.strip, "linked_sha256" => Digest::SHA256.file(linked_wasm).hexdigest,
  "host" => `hostname -s`.strip, "load_average_at_start" => `sysctl -n vm.loadavg`.strip,
  "sample_seconds" => options["sample-seconds"], "samples" => options["samples"], "variants" => record_by_variant_name
) + "\n")

# 3. Each run: native first, then each variant in a fresh headless Chrome.
list_of_sample_arguments = ["--sample-seconds=#{options["sample-seconds"]}", "--samples=#{options["samples"]}"]
served_dir = File.join(build_dir, "served")
FileUtils.mkdir_p(served_dir)
FileUtils.cp(Dir[File.join(BROWSER_DIR, "*.{html,js}")], served_dir)
list_of_variant_names.each { |name| FileUtils.cp(File.join(build_dir, "#{name}.wasm"), served_dir) }
server = WEBrick::HTTPServer.new(BindAddress: "127.0.0.1", Port: 0, DocumentRoot: served_dir,
                                 Logger: WEBrick::Log.new(File::NULL), AccessLog: [],
                                 MimeTypes: WEBrick::HTTPUtils::DefaultMimeTypes.merge("js" => "text/javascript", "wasm" => "application/wasm"))
port = server.config[:Port]
server_thread = Thread.new { server.start }
begin
  Integer(options["runs"]).times do |index|
    output = run_logged!({}, [native_bin, "--place=macos-arm64-native", *list_of_sample_arguments], File.join(build_dir, "native-run#{index + 1}.log"))
    File.write(File.join(out_dir, "native-run#{index + 1}.jsonl"), output.lines.grep(/\A\{/).join)
    list_of_variant_names.each do |name|
      chrome = ChromePipe.new(width: 800, height: 900, scale: 1, mobile: false, label: "codec-#{name}")
      begin
        chrome.navigate("http://127.0.0.1:#{port}/index.html?place=chrome-wasm32-#{name}&wasm=#{name}.wasm" \
                        "&sample_seconds=#{options["sample-seconds"]}&samples=#{options["samples"]}")
        chrome.wait_for("window.codecResult && window.codecResult.isDone", timeout: 900)
        result = JSON.parse(chrome.eval("JSON.stringify(window.codecResult)"))
        if result["isFailed"]
          File.write(File.join(out_dir, "#{name}-run#{index + 1}.failed.txt"), "#{result["error"]}\n#{result["listOfStderr"].join}")
        else
          File.write(File.join(out_dir, "#{name}-run#{index + 1}.jsonl"), result["listOfLines"].map { |line| JSON.generate(line) + "\n" }.join)
        end
      ensure
        chrome.close
      end
    end
  end
ensure
  server.shutdown
  server_thread.join(5)
end

# 4. One table: each variant's median ns per message, and its ratio to native.
def median_by_operation_of(path, place_prefix)
  File.readlines(path).map { |line| JSON.parse(line) }
      .select { |line| line["line"] == "measurement" && line["place"].start_with?(place_prefix) && !line["place"].end_with?("javascript") }
      .map { |line| [[line["message"], line["operation"]], line["median_ns_per_operation"]] }.to_h
end

def median_of(list_of_values)
  sorted = list_of_values.sort
  sorted[sorted.size / 2]
end

list_of_native_medians = Dir[File.join(out_dir, "native-run*.jsonl")].map { |path| median_by_operation_of(path, "macos") }
table = +"| variant | message | operation | wasm ns | native ns | wasm/native |\n|---|---|---|---:|---:|---:|\n"
list_of_variant_names.each do |name|
  list_of_run_medians = Dir[File.join(out_dir, "#{name}-run*.jsonl")].map { |path| median_by_operation_of(path, "chrome-wasm32") }
  next if list_of_run_medians.empty?
  list_of_run_medians.first.keys.select { |key| list_of_native_medians.first.key?(key) }.each do |key|
    wasm_ns = median_of(list_of_run_medians.map { |run| run[key] })
    native_ns = median_of(list_of_native_medians.map { |run| run[key] })
    table << "| #{name} | #{key[0]} | #{key[1]} | #{wasm_ns.round} | #{native_ns.round} | #{(wasm_ns / native_ns).round(2)} |\n"
  end
end
File.write(File.join(out_dir, "variants_table.md"), table)
puts table

# 5. CPU profiles, each variant built again with names kept.
(options["profile"] || "").split(",").each do |name|
  named_path = File.join(build_dir, "#{name}-named.wasm")
  build_variant.call(name, named_path, ["-g"])
  run_logged!({}, ["/usr/bin/ruby", File.join(__dir__, "wasm_cpu_profile.rb"), "--kit", kit_dir, "--out", File.join(out_dir, "profiles"),
                   "--label", name, "--wasm", named_path], File.join(build_dir, "profile-#{name}.log"))
end
