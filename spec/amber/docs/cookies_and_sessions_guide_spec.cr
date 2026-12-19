require "../../spec_helper"
require "../../support/fixture_compiler"
require "file_utils"
require "yaml"

private COOKIES_SESSIONS_GUIDE_REPO_ROOT = File.expand_path("../../..", __DIR__)
private COOKIES_SESSIONS_GUIDE_PATH      = File.join(COOKIES_SESSIONS_GUIDE_REPO_ROOT, "docs/guides/cookies-and-sessions.md")
private COOKIES_SESSIONS_DOCS_INDEX_PATH = File.join(COOKIES_SESSIONS_GUIDE_REPO_ROOT, "docs/README.md")

private def extract_cookies_sessions_guide_blocks(markdown : String, language : String) : Array(String)
  list_of_blocks = [] of String
  current : Array(String)? = nil
  opening = "```#{language}"

  markdown.each_line do |line|
    stripped = line.strip
    if active_lines = current
      if stripped == "```"
        list_of_blocks << active_lines.join("\n")
        current = nil
      else
        active_lines << line
      end
    elsif stripped == opening
      current = [] of String
    end
  end

  list_of_blocks
end

private def rewrite_cookies_sessions_guide_requires(source : String) : String
  source.each_line.map do |line|
    if line.strip == %(require "amber")
      %(require "./src/amber")
    else
      line
    end
  end.join("\n")
end

private def compile_cookies_sessions_guide_block(source : String, block_index : UInt32, cache_dir : String, compiler : String) : Tuple(Bool, String)
  rewritten = rewrite_cookies_sessions_guide_requires(source)
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run(
    compiler,
    ["build", "--no-codegen", "--no-color", "--stdin-filename", "cookies_and_sessions_guide_example_#{block_index}.cr"],
    chdir: COOKIES_SESSIONS_GUIDE_REPO_ROOT,
    env: {"CRYSTAL_CACHE_DIR" => cache_dir},
    input: IO::Memory.new(rewritten),
    output: output,
    error: error,
  )
  {status.success?, "#{output}#{error}"}
end

describe "Cookies and sessions newcomer guide (docs/guides/cookies-and-sessions.md, #2310)" do
  it "is linked from docs/README.md" do
    index = File.read(COOKIES_SESSIONS_DOCS_INDEX_PATH)
    index.should contain("(guides/cookies-and-sessions.md)")
    File.file?(COOKIES_SESSIONS_GUIDE_PATH).should be_true
  end

  it "compiles every Crystal code block with zero warnings" do
    guide = File.read(COOKIES_SESSIONS_GUIDE_PATH)
    list_of_blocks = extract_cookies_sessions_guide_blocks(guide, "crystal")
    list_of_blocks.size.should eq 5

    compiler = FixtureCompiler.executable
    cache_dir = File.tempname("amber_cookies_sessions_guide_cache")
    Dir.mkdir_p(cache_dir)
    begin
      list_of_blocks.each_with_index do |block, index|
        succeeded, diagnostics = compile_cookies_sessions_guide_block(block, index.to_u32, cache_dir, compiler)
        succeeded.should be_true, "Example ##{index + 1} failed to compile:\n#{diagnostics}"
        diagnostics.downcase.should_not contain("warning:"), "Example ##{index + 1} emitted warnings:\n#{diagnostics}"
      end
    ensure
      FileUtils.rm_rf(cache_dir)
    end
  end

  it "uses valid SessionConfig keys in its YAML example" do
    guide = File.read(COOKIES_SESSIONS_GUIDE_PATH)
    list_of_yaml_blocks = extract_cookies_sessions_guide_blocks(guide, "yaml")
    list_of_yaml_blocks.size.should eq 1

    parsed = YAML.parse(list_of_yaml_blocks.first)
    session_node = parsed["session"]
    session_keys = session_node.as_h.keys.map(&.as_s)
    session_keys.should eq [
      "key",
      "store",
      "expires",
      "max_age_seconds",
      "adapter",
      "max_memory_sessions",
    ]

    session_config = Amber::Configuration::SessionConfig.from_yaml(session_node.to_yaml)
    session_config.validate!
    session_config.key.should eq "myapp.session"
    session_config.store.should eq "encrypted_cookie"
    session_config.expires.should eq 3_600
    session_config.max_age_seconds.should eq 86_400
    session_config.adapter.should eq "redis"
    session_config.max_memory_sessions.should eq 2_500
  end
end
