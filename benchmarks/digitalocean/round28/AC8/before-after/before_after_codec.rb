#!/usr/bin/ruby
# AC8 before and after: the AC4 codec program on this Mac, natively and in the
# kit's headless Chrome, 3 passes each, built first by the released crystal-alpha
# (before) and then by the compiler built from crystal-ac8 (after). Run from a
# folder holding amber/, kit/ and crystal-ac8/; writes out/before and out/after.
require "open3"
require "fileutils"

ROOT = Dir.pwd
OUT = File.join(ROOT, "out")
FileUtils.mkdir_p(OUT)

def step!(env, words, log, chdir: ROOT)
  output, status = Open3.capture2e(env, *words, chdir: chdir)
  File.open(File.join(OUT, log), "a") { |file| file.write("$ #{words.join(" ")}\n#{output}\n") }
  raise "failed: #{words.join(" ")}\n#{output[-2000..-1] || output}" unless status.success?
  output
end

brew_path = "/opt/homebrew/bin:/opt/homebrew/opt/llvm@21/bin:/usr/bin:/bin:/usr/sbin:/sbin"
source = File.join(ROOT, "crystal-ac8")
installed_library_path = `/opt/homebrew/bin/crystal-alpha env CRYSTAL_LIBRARY_PATH`.strip
bootstrap = File.read(File.realpath("/opt/homebrew/bin/crystal-alpha"))[/exec "([^"]+)"/, 1] or raise "no crystal-alpha binary"
build_env = { "PATH" => brew_path, "LLVM_CONFIG" => "/opt/homebrew/opt/llvm@21/bin/llvm-config",
              "CRYSTAL_PATH" => "lib:#{File.join(source, "src")}", "CRYSTAL_LIBRARY_PATH" => installed_library_path }
step!(build_env, ["make", "crystal", "CRYSTAL=#{bootstrap}", "FLAGS=--no-debug"], "compiler-build.log", chdir: source)

# The changed compiler, wrapped like crystal-alpha: its own source, and the installed
# native libraries unless the caller (the kit's wasm environment) names others.
wrapper = File.join(ROOT, "crystal-ac8-compiler")
File.write(wrapper, <<~SH)
  #!/bin/sh
  export CRYSTAL_PATH="lib:#{File.join(source, "src")}"
  export CRYSTAL_LIBRARY_PATH="${CRYSTAL_LIBRARY_PATH:-#{installed_library_path}}"
  exec "#{File.join(source, ".build", "crystal")}" "$@"
SH
File.chmod(0o755, wrapper)
step!({}, [wrapper, "--version"], "compiler-build.log")

runner = File.join(ROOT, "amber", "benchmarks", "codec", "run_codec_on_mac.rb")
kit_commit = File.read(File.join(ROOT, "KIT_COMMIT")).strip
{ "before" => "crystal-alpha", "after" => wrapper }.each do |label, compiler|
  step!({ "PATH" => brew_path }, ["/usr/bin/ruby", runner, "--kit", File.join(ROOT, "kit"), "--kit-commit", kit_commit,
                                  "--out", File.join(OUT, label), "--runs", "3", "--crystal", compiler, "--card", "AC8"],
        "#{label}.log", chdir: File.join(ROOT, "amber"))
end
puts "before and after written to #{OUT}"
