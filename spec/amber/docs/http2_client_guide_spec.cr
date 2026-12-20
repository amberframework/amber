require "../../spec_helper"
require "../../support/fixture_compiler"
require "file_utils"

private HTTP2_CLIENT_GUIDE_REPO_ROOT = File.expand_path("../../..", __DIR__)
private HTTP2_CLIENT_GUIDE_PATH      = File.join(HTTP2_CLIENT_GUIDE_REPO_ROOT, "docs/guides/http2-client.md")
private HTTP2_CLIENT_DOCS_INDEX_PATH = File.join(HTTP2_CLIENT_GUIDE_REPO_ROOT, "docs/README.md")

# Track other languages too, so a literal Crystal fence in a longer example stays text.
private def extract_http2_client_guide_blocks(markdown : String) : Array(String)
  list_of_blocks = [] of String
  list_of_lines = [] of String
  opening = ""
  is_crystal = false

  markdown.each_line do |line|
    fence = line.match(/\A {0,3}(`{3,}|~{3,})(.*)\z/)
    if opening.empty?
      next unless fence
      next if fence[1].starts_with?('`') && fence[2].includes?('`')
      opening = fence[1]
      is_crystal = fence[2].split.first? == "crystal"
    elsif fence && fence[1].starts_with?(opening) && fence[2].blank?
      if is_crystal
        source = list_of_lines.join("\n")
        raise ArgumentError.new("Empty Crystal example in HTTP/2 client guide") if source.blank?
        list_of_blocks << source
        list_of_lines.clear
      end
      opening = ""
    elsif is_crystal
      list_of_lines << line
    end
  end

  raise ArgumentError.new("Unclosed code fence in HTTP/2 client guide") unless opening.empty?
  list_of_blocks
end

private def rewrite_http2_client_guide_requires(source : String) : String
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

private def compile_http2_client_guide_block(source : String, block_index : UInt8, cache_dir : String, compiler : String) : Tuple(Bool, String)
  rewritten = rewrite_http2_client_guide_requires(source)
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run(
    compiler,
    ["build", "--no-codegen", "--no-color", "--stdin-filename", "http2_client_guide_example_#{block_index}.cr"],
    chdir: HTTP2_CLIENT_GUIDE_REPO_ROOT,
    env: {"CRYSTAL_CACHE_DIR" => cache_dir},
    input: IO::Memory.new(rewritten),
    output: output,
    error: error,
  )
  {status.success?, "#{output}#{error}"}
end

describe "HTTP/2 client newcomer guide (docs/guides/http2-client.md, #2307)" do
  it "is linked from docs/README.md" do
    index = File.read(HTTP2_CLIENT_DOCS_INDEX_PATH)
    index.should contain("[HTTP/2 Client](guides/http2-client.md)")
    File.file?(HTTP2_CLIENT_GUIDE_PATH).should be_true
  end

  it "uses the documented limits on a new client" do
    client = Amber::HTTP2::Client.new("localhost")
    client.max_http1_connections.should eq 32_u8
    client.max_retries.should eq 3_u8
    client.max_response_body_bytesize.should eq 67_108_864_u32
    client.read_timeout.should eq 60.seconds
    client.ping_timeout.should eq 20.seconds
  end

  it "collects adjacent Crystal fences in order and skips literal fences inside other languages" do
    markdown = "````text\n```crystal\nignored\n```\n````\n" \
               "   ~~~ crystal title=one\nfirst\n~~~~\n````crystal title=two\nsecond\n````"
    extract_http2_client_guide_blocks(markdown).should eq ["first", "second"]
    extract_http2_client_guide_blocks("``crystal\nshort\n``\n    ~~~crystal\nindented\n    ~~~").should be_empty
  end

  it "rejects a final example with a missing, short or mismatched closing fence" do
    guide = File.read(HTTP2_CLIENT_GUIDE_PATH)
    {"", "```", "~~~~"}.each do |closer|
      error = expect_raises(ArgumentError) do
        extract_http2_client_guide_blocks("#{guide}\n````crystal\nbroken(\n#{closer}")
      end
      error.message.should eq "Unclosed code fence in HTTP/2 client guide"
    end
  end

  it "rejects an empty Crystal example" do
    error = expect_raises(ArgumentError) { extract_http2_client_guide_blocks("```crystal\n \n```") }
    error.message.should eq "Empty Crystal example in HTTP/2 client guide"
  end

  it "compiles every Crystal code block with zero warnings" do
    guide = File.read(HTTP2_CLIENT_GUIDE_PATH)
    list_of_blocks = extract_http2_client_guide_blocks(guide)
    list_of_blocks.size.should eq 5

    compiler = FixtureCompiler.executable
    cache_dir = File.tempname("amber_http2_client_guide_cache")
    Dir.mkdir_p(cache_dir)
    begin
      list_of_blocks.each_with_index do |block, index|
        succeeded, diagnostics = compile_http2_client_guide_block(block, index.to_u8, cache_dir, compiler)
        succeeded.should be_true, "Example ##{index + 1} failed to compile:\n#{diagnostics}"
        diagnostics.downcase.should_not contain("warning:"), "Example ##{index + 1} emitted warnings:\n#{diagnostics}"
      end
    ensure
      FileUtils.rm_rf(cache_dir)
    end
  end
end
