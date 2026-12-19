require "../../spec_helper"
require "../../support/fixture_compiler"
require "file_utils"
require "yaml"

private WEBSOCKETS_GUIDE_REPO_ROOT = File.expand_path("../../..", __DIR__)
private WEBSOCKETS_GUIDE_PATH      = File.join(WEBSOCKETS_GUIDE_REPO_ROOT, "docs/guides/websockets.md")
private WEBSOCKETS_DOCS_INDEX_PATH = File.join(WEBSOCKETS_GUIDE_REPO_ROOT, "docs/README.md")

private def extract_rfc8441_section(markdown : String) : String
  marker = "## WebSockets Over HTTP/2 (RFC 8441)"
  parts = markdown.split(marker, 2)
  raise "Missing RFC 8441 section in docs/guides/websockets.md" unless parts.size == 2
  parts[1].split("\n## Testing WebSockets", 2).first
end

private def extract_rfc8441_blocks(section : String, language : String) : Array(String)
  list_of_blocks = [] of String
  current : Array(String)? = nil
  opening = "```#{language}"

  section.each_line do |line|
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

private def rewrite_websockets_guide_requires(source : String) : String
  source.each_line.map do |line|
    if line.strip == %(require "amber")
      %(require "./src/amber")
    else
      line
    end
  end.join("\n")
end

private def compile_rfc8441_block(source : String, block_index : UInt32, cache_dir : String, compiler : String) : Tuple(Bool, String)
  rewritten = rewrite_websockets_guide_requires(source)
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run(
    compiler,
    ["build", "--no-codegen", "--no-color", "--stdin-filename", "websockets_rfc8441_example_#{block_index}.cr"],
    chdir: WEBSOCKETS_GUIDE_REPO_ROOT,
    env: {"CRYSTAL_CACHE_DIR" => cache_dir},
    input: IO::Memory.new(rewritten),
    output: output,
    error: error,
  )
  {status.success?, "#{output}#{error}"}
end

describe "WebSockets RFC 8441 guide section (docs/guides/websockets.md, #2288)" do
  it "is linked from docs/README.md" do
    index = File.read(WEBSOCKETS_DOCS_INDEX_PATH)
    index.should contain("(guides/websockets.md)")
    index.should contain("RFC 8441")
    File.file?(WEBSOCKETS_GUIDE_PATH).should be_true
  end

  it "compiles every Crystal code block in the RFC 8441 section with zero warnings" do
    section = extract_rfc8441_section(File.read(WEBSOCKETS_GUIDE_PATH))
    list_of_blocks = extract_rfc8441_blocks(section, "crystal")
    list_of_blocks.size.should eq 2

    compiler = FixtureCompiler.executable
    cache_dir = File.tempname("amber_websockets_rfc8441_guide_cache")
    Dir.mkdir_p(cache_dir)
    begin
      list_of_blocks.each_with_index do |block, index|
        succeeded, diagnostics = compile_rfc8441_block(block, index.to_u32, cache_dir, compiler)
        succeeded.should be_true, "Example ##{index + 1} failed to compile:\n#{diagnostics}"
        diagnostics.downcase.should_not contain("warning:"), "Example ##{index + 1} emitted warnings:\n#{diagnostics}"
      end
    ensure
      FileUtils.rm_rf(cache_dir)
    end
  end

  it "uses valid HTTP2Config keys in the RFC 8441 YAML example" do
    section = extract_rfc8441_section(File.read(WEBSOCKETS_GUIDE_PATH))
    list_of_yaml_blocks = extract_rfc8441_blocks(section, "yaml")
    list_of_yaml_blocks.size.should eq 1

    parsed = YAML.parse(list_of_yaml_blocks.first)
    http2_node = parsed["server"]["http2"]
    http2_keys = http2_node.as_h.keys.map(&.as_s)
    http2_keys.should eq ["enabled", "extended_connect"]

    http2_config = Amber::Configuration::HTTP2Config.from_yaml(http2_node.to_yaml)
    http2_config.validate!
    http2_config.enabled?.should be_true
    http2_config.allows_extended_connect?.should be_true

    disabled_map = Hash(String, Bool).new
    http2_keys.each { |key| disabled_map[key] = false }
    disabled_config = Amber::Configuration::HTTP2Config.from_yaml(disabled_map.to_yaml)
    disabled_config.validate!
    disabled_config.enabled?.should be_false
    disabled_config.allows_extended_connect?.should be_false
  end
end
