require "../../spec_helper"
require "../../support/fixture_compiler"
require "file_utils"
require "yaml"

private HTTP1_GUIDE_REPO_ROOT = File.expand_path("../../..", __DIR__)
private HTTP1_GUIDE_PATH      = File.join(HTTP1_GUIDE_REPO_ROOT, "docs/guides/http1.md")
private HTTP1_DOCS_INDEX_PATH = File.join(HTTP1_GUIDE_REPO_ROOT, "docs/README.md")

private def extract_http1_guide_blocks(markdown : String, language : String) : Array(String)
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

private def rewrite_http1_guide_requires(source : String) : String
  source.each_line.map do |line|
    case line.strip
    when %(require "amber")
      %(require "./src/amber")
    when %(require "amber/tls")
      %(require "./src/amber/tls")
    else
      line
    end
  end.join("\n")
end

private def compile_http1_guide_block(source : String, block_index : UInt32, cache_dir : String, compiler : String) : Tuple(Bool, String)
  rewritten = rewrite_http1_guide_requires(source)
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run(
    compiler,
    ["build", "--no-codegen", "--no-color", "--stdin-filename", "http1_guide_example_#{block_index}.cr"],
    chdir: HTTP1_GUIDE_REPO_ROOT,
    env: {"CRYSTAL_CACHE_DIR" => cache_dir},
    input: IO::Memory.new(rewritten),
    output: output,
    error: error,
  )
  {status.success?, "#{output}#{error}"}
end

describe "HTTP/1.1 newcomer guide (docs/guides/http1.md, #2288)" do
  it "is linked from docs/README.md" do
    index = File.read(HTTP1_DOCS_INDEX_PATH)
    index.should contain("(guides/http1.md)")
    File.file?(HTTP1_GUIDE_PATH).should be_true
  end

  it "compiles every Crystal code block with zero warnings" do
    guide = File.read(HTTP1_GUIDE_PATH)
    list_of_blocks = extract_http1_guide_blocks(guide, "crystal")
    list_of_blocks.size.should eq 5

    compiler = FixtureCompiler.executable
    cache_dir = File.tempname("amber_http1_guide_cache")
    Dir.mkdir_p(cache_dir)
    begin
      list_of_blocks.each_with_index do |block, index|
        succeeded, diagnostics = compile_http1_guide_block(block, index.to_u32, cache_dir, compiler)
        succeeded.should be_true, "Example ##{index + 1} failed to compile:\n#{diagnostics}"
        diagnostics.downcase.should_not contain("warning:"), "Example ##{index + 1} emitted warnings:\n#{diagnostics}"
      end
    ensure
      FileUtils.rm_rf(cache_dir)
    end
  end

  it "uses valid ServerConfig keys in its YAML example" do
    guide = File.read(HTTP1_GUIDE_PATH)
    list_of_yaml_blocks = extract_http1_guide_blocks(guide, "yaml")
    list_of_yaml_blocks.size.should eq 1

    parsed = YAML.parse(list_of_yaml_blocks.first)
    server_config = Amber::Configuration::ServerConfig.from_yaml(parsed["server"].to_yaml)
    server_config.validate!
    server_config.listen_backlog.should eq 4_096_u16
    server_config.max_connections.should eq 3_000_u32
    server_config.keep_alive_timeout_seconds.should eq 150
    server_config.keep_alive_timeout_under_pressure_seconds.should eq 5
    server_config.request_head_timeout_seconds.should eq 10
    server_config.request_body_timeout_seconds.should eq 30
    server_config.write_timeout_seconds.should eq 30
  end
end
