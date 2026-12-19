require "../../spec_helper"
require "../../support/fixture_compiler"
require "file_utils"
require "yaml"

private UPLOADS_GUIDE_REPO_ROOT = File.expand_path("../../..", __DIR__)
private UPLOADS_GUIDE_PATH      = File.join(UPLOADS_GUIDE_REPO_ROOT, "docs/guides/uploads.md")
private UPLOADS_DOCS_INDEX_PATH = File.join(UPLOADS_GUIDE_REPO_ROOT, "docs/README.md")

private def extract_uploads_guide_blocks(markdown : String, language : String) : Array(String)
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

private def rewrite_uploads_guide_requires(source : String) : String
  source.each_line.map do |line|
    if line.strip == %(require "amber")
      %(require "./src/amber")
    else
      line
    end
  end.join("\n")
end

private def compile_uploads_guide_block(source : String, block_index : UInt32, cache_dir : String, compiler : String) : Tuple(Bool, String)
  rewritten = rewrite_uploads_guide_requires(source)
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run(
    compiler,
    ["build", "--no-codegen", "--no-color", "--stdin-filename", "uploads_guide_example_#{block_index}.cr"],
    chdir: UPLOADS_GUIDE_REPO_ROOT,
    env: {"CRYSTAL_CACHE_DIR" => cache_dir},
    input: IO::Memory.new(rewritten),
    output: output,
    error: error,
  )
  {status.success?, "#{output}#{error}"}
end

describe "File uploads newcomer guide (docs/guides/uploads.md, #2288)" do
  it "is linked from docs/README.md" do
    index = File.read(UPLOADS_DOCS_INDEX_PATH)
    index.should contain("(guides/uploads.md)")
    File.file?(UPLOADS_GUIDE_PATH).should be_true
  end

  it "compiles every Crystal code block with zero warnings" do
    guide = File.read(UPLOADS_GUIDE_PATH)
    list_of_blocks = extract_uploads_guide_blocks(guide, "crystal")
    list_of_blocks.size.should eq 4

    compiler = FixtureCompiler.executable
    cache_dir = File.tempname("amber_uploads_guide_cache")
    Dir.mkdir_p(cache_dir)
    begin
      list_of_blocks.each_with_index do |block, index|
        succeeded, diagnostics = compile_uploads_guide_block(block, index.to_u32, cache_dir, compiler)
        succeeded.should be_true, "Example ##{index + 1} failed to compile:\n#{diagnostics}"
        diagnostics.downcase.should_not contain("warning:"), "Example ##{index + 1} emitted warnings:\n#{diagnostics}"
      end
    ensure
      FileUtils.rm_rf(cache_dir)
    end
  end

  it "uses valid ParamsConfig keys in its YAML example" do
    guide = File.read(UPLOADS_GUIDE_PATH)
    list_of_yaml_blocks = extract_uploads_guide_blocks(guide, "yaml")
    list_of_yaml_blocks.size.should eq 1

    parsed = YAML.parse(list_of_yaml_blocks.first)
    params_node = parsed["params"]
    params_keys = params_node.as_h.keys.map(&.as_s)
    params_keys.should eq [
      "max_multipart_body_bytes",
      "max_file_bytes",
      "max_part_header_bytes",
      "max_multipart_restore_bytes",
      "max_params",
    ]

    params_config = Amber::Configuration::ParamsConfig.from_yaml(params_node.to_yaml)
    params_config.validate!
    params_config.max_multipart_body_bytes.should eq 134_217_728_i64
    params_config.max_file_bytes.should eq 67_108_864_i64
    params_config.max_part_header_bytes.should eq 16_384
    params_config.max_multipart_restore_bytes.should eq 8_388_608_i64
    params_config.max_params.should eq 1_000

    non_default_values = [65_536_i64, 32_768_i64, 4_096_i64, 2_048_i64, 250_i64]
    non_default_map = Hash(String, Int64).new
    params_keys.each_with_index { |key, index| non_default_map[key] = non_default_values[index] }
    non_default_config = Amber::Configuration::ParamsConfig.from_yaml(non_default_map.to_yaml)
    non_default_config.validate!
    non_default_config.max_multipart_body_bytes.should eq 65_536_i64
    non_default_config.max_file_bytes.should eq 32_768_i64
    non_default_config.max_part_header_bytes.should eq 4_096
    non_default_config.max_multipart_restore_bytes.should eq 2_048_i64
    non_default_config.max_params.should eq 250
  end
end
