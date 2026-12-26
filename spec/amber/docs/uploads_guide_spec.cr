require "../../spec_helper"
require "../../support/fixture_compiler"
require "file_utils"
require "yaml"

private UPLOADS_GUIDE_REPO_ROOT = File.expand_path("../../..", __DIR__)
private UPLOADS_GUIDE_PATH      = File.join(UPLOADS_GUIDE_REPO_ROOT, "docs/guides/uploads.md")
private UPLOADS_DOCS_INDEX_PATH = File.join(UPLOADS_GUIDE_REPO_ROOT, "docs/README.md")

# Track other languages too, so a literal example inside a longer fence stays literal.
private UPLOADS_CODE_FENCE = /\A {0,3}(`{3,}|~{3,})(.*)\z/

private def extract_uploads_guide_blocks(markdown : String, language : String) : Array(String)
  list_of_blocks = [] of String
  open_fence : String? = nil
  current : Array(String)? = nil

  markdown.each_line do |line|
    match = UPLOADS_CODE_FENCE.match(line)
    if fence = open_fence
      if match && match[1].starts_with?(fence) && match[2].strip(" \t").empty?
        if lines = current
          list_of_blocks << lines.join("\n")
        end
        current = nil
        open_fence = nil
      elsif lines = current
        lines << line
      end
    elsif match
      next if match[1].starts_with?('`') && match[2].includes?('`')
      open_fence = match[1]
      current = [] of String if match[2].split.first? == language
    end
  end

  raise ArgumentError.new("Unclosed code fence #{open_fence} in #{UPLOADS_GUIDE_PATH}") if open_fence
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

private def compile_uploads_guide_block(source : String, block_index : UInt8, cache_dir : String, compiler : String) : Tuple(Bool, String)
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
    index.should contain("[File Uploads](guides/uploads.md)")
    File.file?(UPLOADS_GUIDE_PATH).should be_true
  end

  it "says that the restore limit drains the body where the other limits refuse" do
    paragraph = File.read(UPLOADS_GUIDE_PATH).each_line.find!(&.starts_with?("Exceeding any of the first four limits"))

    paragraph.should contain("raises `Amber::Exceptions::ParameterLimitExceeded` (`400 Bad Request`)")
    paragraph.should contain("Exceeding `max_multipart_restore_bytes` raises nothing: Amber parses the form and leaves `request.body` drained")
    paragraph.should contain("parameter_limits_one_past_spec.cr#L1043")
  end

  it "compiles every Crystal code block with zero warnings" do
    guide = File.read(UPLOADS_GUIDE_PATH)
    list_of_blocks = extract_uploads_guide_blocks(guide, "crystal")
    list_of_blocks.size.should eq 4_u8
    list_of_blocks.first.lines.last.should eq "Amber::Server.start"

    # A quoted example must be skipped before collecting the next one.
    quoted = "````markdown\n```crystal\nliteral\n```\n````\n"
    extract_uploads_guide_blocks(quoted, "crystal").should be_empty
    opening = "#{quoted}   ~~~crystal title=`upload`\n"
    expect_raises(ArgumentError, "Unclosed code fence ~~~ in #{UPLOADS_GUIDE_PATH}") do
      extract_uploads_guide_blocks("#{opening}body\n~~", "crystal")
    end
    extract_uploads_guide_blocks("#{opening}body\n~~~~\nafter", "crystal").should eq ["body"]

    compiler = FixtureCompiler.executable
    cache_dir = File.tempname("amber_uploads_guide_cache")
    Dir.mkdir_p(cache_dir)
    begin
      list_of_blocks.each_with_index do |block, index|
        succeeded, diagnostics = compile_uploads_guide_block(block, index.to_u8, cache_dir, compiler)
        succeeded.should be_true, "Example ##{index + 1} failed to compile:\n#{diagnostics}"
        diagnostics.downcase.should_not contain("warning:"), "Example ##{index + 1} emitted warnings:\n#{diagnostics}"
      end
    ensure
      FileUtils.rm_rf(cache_dir)
    end
  end

  it "loads the five upload limits from the YAML example through AppConfig" do
    guide = File.read(UPLOADS_GUIDE_PATH)
    list_of_yaml_blocks = extract_uploads_guide_blocks(guide, "yaml")
    list_of_yaml_blocks.size.should eq 1_u8

    yaml = list_of_yaml_blocks.first
    parsed = YAML.parse(yaml)
    parsed.as_h.keys.map(&.as_s).should eq ["params"]
    parsed["params"].as_h.keys.map(&.as_s).sort.should eq [
      "max_file_bytes",
      "max_multipart_body_bytes",
      "max_multipart_restore_bytes",
      "max_params",
      "max_part_header_bytes",
    ]

    params_config = Amber::Configuration::AppConfig.from_yaml(yaml).params
    params_config.validate!
    params_config.max_multipart_body_bytes.should eq 65_536
    params_config.max_file_bytes.should eq 32_768
    params_config.max_part_header_bytes.should eq 4_096
    params_config.max_multipart_restore_bytes.should eq 2_048
    params_config.max_params.should eq 250
  end
  {% if flag?(:unix) %}
    it "creates a private destination on Unix and leaves existing permissions unchanged" do
      example = extract_uploads_guide_blocks(File.read(UPLOADS_GUIDE_PATH), "crystal").last
      setup = example.lines.select(&.strip.starts_with?("Dir.mkdir_p("))
      setup.size.should eq 1_u8

      # Run the example's setup with a permissive umask isolated to the child.
      root = File.tempname("amber_uploads_destination")
      Dir.mkdir(root, 0o700)
      begin
        destination = File.join(root, "storage/documents")
        executable = File.join(root, "setup")
        diagnostics = IO::Memory.new
        status = Process.run(
          FixtureCompiler.executable,
          ["build", "--no-color", "--stdin-filename", "setup.cr", "-o", executable],
          input: IO::Memory.new("LibC.umask(0o000)\n#{setup.first}"),
          error: diagnostics,
        )
        status.success?.should be_true, diagnostics.to_s
        diagnostics.to_s.downcase.should_not contain("warning:")

        Dir.exists?(destination).should be_false
        Process.run(executable, chdir: root).success?.should be_true
        (File.info(destination).permissions.value & 0o777).should eq 0o700

        File.chmod(destination, 0o701)
        Process.run(executable, chdir: root).success?.should be_true
        (File.info(destination).permissions.value & 0o777).should eq 0o701
      ensure
        FileUtils.rm_rf(root)
      end
    end
  {% end %}
end
