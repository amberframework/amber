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
    if line.strip == %(require "amber")
      %(require "./src/amber")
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
    server_node = parsed["server"]
    server_keys = server_node.as_h.keys.map(&.as_s)
    server_keys.should eq [
      "listen_backlog",
      "max_connections",
      "keep_alive_timeout_seconds",
      "keep_alive_timeout_under_pressure_seconds",
      "request_head_timeout_seconds",
      "request_body_timeout_seconds",
      "write_timeout_seconds",
    ]

    server_config = Amber::Configuration::ServerConfig.from_yaml(server_node.to_yaml)
    server_config.validate!
    server_config.listen_backlog.should eq 4_096_u16
    server_config.max_connections.should eq 3_000_u32
    server_config.keep_alive_timeout_seconds.should eq 150
    server_config.keep_alive_timeout_under_pressure_seconds.should eq 5
    server_config.request_head_timeout_seconds.should eq 10
    server_config.request_body_timeout_seconds.should eq 30
    server_config.write_timeout_seconds.should eq 30

    non_default_values = [2_048, 1_500, 90, 12, 15, 45, 60]
    non_default_map = Hash(String, Int32).new
    server_keys.each_with_index { |key, index| non_default_map[key] = non_default_values[index] }
    non_default_config = Amber::Configuration::ServerConfig.from_yaml(non_default_map.to_yaml)
    non_default_config.validate!
    non_default_config.listen_backlog.should eq 2_048_u16
    non_default_config.max_connections.should eq 1_500_u32
    non_default_config.keep_alive_timeout_seconds.should eq 90
    non_default_config.keep_alive_timeout_under_pressure_seconds.should eq 12
    non_default_config.request_head_timeout_seconds.should eq 15
    non_default_config.request_body_timeout_seconds.should eq 45
    non_default_config.write_timeout_seconds.should eq 60
  end
end
