require "../../spec_helper"
require "../../support/fixture_compiler"
require "file_utils"
require "yaml"

private HTTP2_GUIDE_REPO_ROOT = File.expand_path("../../..", __DIR__)
private HTTP2_GUIDE_PATH      = File.join(HTTP2_GUIDE_REPO_ROOT, "docs/guides/http2.md")
private HTTP2_DOCS_INDEX_PATH = File.join(HTTP2_GUIDE_REPO_ROOT, "docs/README.md")

private def extract_http2_guide_blocks(markdown : String, language : String) : Array(String)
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

private def rewrite_http2_guide_requires(source : String) : String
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

private def compile_http2_guide_block(source : String, block_index : UInt32, cache_dir : String, compiler : String) : Tuple(Bool, String)
  rewritten = rewrite_http2_guide_requires(source)
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run(
    compiler,
    ["build", "--no-codegen", "--no-color", "--stdin-filename", "http2_guide_example_#{block_index}.cr"],
    chdir: HTTP2_GUIDE_REPO_ROOT,
    env: {"CRYSTAL_CACHE_DIR" => cache_dir},
    input: IO::Memory.new(rewritten),
    output: output,
    error: error,
  )
  {status.success?, "#{output}#{error}"}
end

describe "HTTP/2 newcomer guide (docs/guides/http2.md, #2288)" do
  it "is linked from docs/README.md" do
    index = File.read(HTTP2_DOCS_INDEX_PATH)
    index.should contain("(guides/http2.md)")
    File.file?(HTTP2_GUIDE_PATH).should be_true
  end

  it "compiles every Crystal code block with zero warnings" do
    guide = File.read(HTTP2_GUIDE_PATH)
    list_of_blocks = extract_http2_guide_blocks(guide, "crystal")
    list_of_blocks.size.should eq 6

    compiler = FixtureCompiler.executable
    cache_dir = File.tempname("amber_http2_guide_cache")
    Dir.mkdir_p(cache_dir)
    begin
      list_of_blocks.each_with_index do |block, index|
        succeeded, diagnostics = compile_http2_guide_block(block, index.to_u32, cache_dir, compiler)
        succeeded.should be_true, "Example ##{index + 1} failed to compile:\n#{diagnostics}"
        diagnostics.downcase.should_not contain("warning:"), "Example ##{index + 1} emitted warnings:\n#{diagnostics}"
      end
    ensure
      FileUtils.rm_rf(cache_dir)
    end
  end

  it "uses valid HTTP2Config keys in its YAML example" do
    guide = File.read(HTTP2_GUIDE_PATH)
    list_of_yaml_blocks = extract_http2_guide_blocks(guide, "yaml")
    list_of_yaml_blocks.size.should eq 1

    parsed = YAML.parse(list_of_yaml_blocks.first)
    http2_node = parsed["server"]["http2"]
    http2_keys = http2_node.as_h.keys.map(&.as_s)
    http2_keys.should eq ["enabled", "h2c", "limits"]

    http2_config = Amber::Configuration::HTTP2Config.from_yaml(http2_node.to_yaml)
    http2_config.validate!
    http2_config.enabled?.should be_true
    http2_config.serves_h2c?.should be_true
    http2_config.limits.should eq "internal_server"

    alternate_yaml = "#{http2_keys[0]}: false\n#{http2_keys[1]}: false\n#{http2_keys[2]}: public_server\n"
    alternate_config = Amber::Configuration::HTTP2Config.from_yaml(alternate_yaml)
    alternate_config.validate!
    alternate_config.enabled?.should be_false
    alternate_config.serves_h2c?.should be_false
    alternate_config.limits.should eq "public_server"
  end
end
