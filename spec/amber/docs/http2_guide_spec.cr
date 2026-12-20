require "../../spec_helper"
require "../../support/fixture_compiler"
require "file_utils"
require "yaml"

private HTTP2_GUIDE_REPO_ROOT = File.expand_path("../../..", __DIR__)
private HTTP2_GUIDE_PATH      = File.join(HTTP2_GUIDE_REPO_ROOT, "docs/guides/http2.md")
private HTTP2_DOCS_INDEX_PATH = File.join(HTTP2_GUIDE_REPO_ROOT, "docs/README.md")

private def extract_http2_guide_blocks(markdown : String, language : String) : Array(String)
  markdown.scan(/^```#{language}\n(.*?)^```$/m).map(&.[1])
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

private def compile_http2_guide_block(source : String, block_index : UInt8, cache_dir : String, compiler : String) : Tuple(Bool, String)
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

private def http2_guide_preset_values(limits : Mica::HTTP2::ConnectionLimits) : Hash(String, String)
  {
    "max_concurrent_streams"        => limits.max_concurrent_streams.format(delimiter: '_'),
    "initial_window_size"           => limits.initial_window_size.format(delimiter: '_'),
    "connection_window_size"        => limits.connection_window_size.format(delimiter: '_'),
    "max_header_list_bytes"         => limits.max_header_list_bytes.format(delimiter: '_'),
    "header_table_size"             => limits.hpack_limits.max_table_bytes.format(delimiter: '_'),
    "max_streams_per_connection"    => limits.max_streams_per_connection.format(delimiter: '_'),
    "max_frame_size"                => limits.frame_limits.max_frame_size.format(delimiter: '_'),
    "max_header_block_bytes"        => limits.frame_limits.max_header_block_bytes.format(delimiter: '_'),
    "max_continuation_frames"       => limits.frame_limits.max_continuation_frames.to_s,
    "max_resets_per_window"         => limits.max_resets_per_window.format(delimiter: '_'),
    "reset_ratio_floor"             => limits.reset_ratio_floor.to_s,
    "max_control_frames_per_window" => limits.max_control_frames_per_window.format(delimiter: '_'),
    "abuse_window"                  => "#{limits.abuse_window.total_seconds} s",
    "max_outbound_queue_bytes"      => limits.max_outbound_queue_bytes.format(delimiter: '_'),
  }
end

describe "HTTP/2 newcomer guide (docs/guides/http2.md, #2306)" do
  it "is linked from docs/README.md" do
    index = File.read(HTTP2_DOCS_INDEX_PATH)
    index.should contain("[HTTP/2 Server](guides/http2.md)")
    File.file?(HTTP2_GUIDE_PATH).should be_true
  end

  it "compiles every Crystal code block with zero warnings" do
    guide = File.read(HTTP2_GUIDE_PATH)
    list_of_blocks = extract_http2_guide_blocks(guide, "crystal")
    # Account for both delimiters of all five examples and the YAML snippet.
    # An extra, unsupported or unfinished fence must fail the check too.
    guide.lines.count(&.matches?(/\A\s*(?:`{3,}|~{3,})/)).should eq 12
    list_of_blocks.size.should eq 5

    compiler = FixtureCompiler.executable
    cache_dir = File.tempname("amber_http2_guide_cache")
    Dir.mkdir_p(cache_dir)
    begin
      list_of_blocks.each_with_index do |block, index|
        succeeded, diagnostics = compile_http2_guide_block(block, index.to_u8, cache_dir, compiler)
        succeeded.should be_true, "Example ##{index + 1} failed to compile:\n#{diagnostics}"
        diagnostics.downcase.should_not contain("warning:"), "Example ##{index + 1} emitted warnings:\n#{diagnostics}"
      end
    ensure
      FileUtils.rm_rf(cache_dir)
    end
  end

  it "loads the YAML example through AppConfig with the documented server.http2 keys" do
    guide = File.read(HTTP2_GUIDE_PATH)
    list_of_yaml_blocks = extract_http2_guide_blocks(guide, "yaml")
    list_of_yaml_blocks.size.should eq 1

    parsed = YAML.parse(list_of_yaml_blocks.first)
    parsed.as_h.keys.map(&.as_s).should eq ["server"]
    parsed["server"].as_h.keys.map(&.as_s).should eq ["http2"]
    http2_node = parsed["server"]["http2"]
    http2_node.as_h.keys.map(&.as_s).should eq ["enabled", "h2c", "limits"]

    http2_config = Amber::Configuration::AppConfig.from_yaml(list_of_yaml_blocks.first).server.http2
    http2_config.validate!
    http2_config.enabled?.should be_true
    http2_config.serves_h2c?.should be_true
    http2_config.limits.should eq "internal_server"

    {false, true}.each do |enabled|
      alternate_yaml = "server:\n  http2:\n    enabled: #{enabled}\n    h2c: false\n    limits: public_server\n"
      alternate = Amber::Configuration::AppConfig.from_yaml(alternate_yaml).server.http2
      alternate.validate!
      alternate.enabled?.should eq enabled
      alternate.serves_h2c?.should be_false
      alternate.limits.should eq "public_server"
    end
  end

  it "matches every limit in the guide to the public and internal server presets" do
    config = Amber::Configuration::HTTP2Config.new
    config.limits.should eq "public_server"
    public_values = http2_guide_preset_values(Amber::HTTP2::ConnectionPolicy.limits_for(config))
    config.limits = "internal_server"
    internal_values = http2_guide_preset_values(Amber::HTTP2::ConnectionPolicy.limits_for(config))

    list_of_rows = ["| Limit | `public_server` | `internal_server` |", "|---|---:|---:|"]
    public_values.each do |setting, value|
      list_of_rows << "| `#{setting}` | #{value} | #{internal_values[setting]} |"
    end
    File.read(HTTP2_GUIDE_PATH).lines.select(&.starts_with?('|')).should eq list_of_rows
  end
end
