require "../../spec_helper"
require "../../support/fixture_compiler"
require "file_utils"
require "yaml"

private SECURITY_GUIDE_ROOT = File.expand_path("../../..", __DIR__)
private SECURITY_GUIDE_PATH = File.join(SECURITY_GUIDE_ROOT, "docs/guides/security.md")

private def security_guide_blocks(language : String) : Array(String)
  File.file?(SECURITY_GUIDE_PATH).should be_true, "Missing docs/guides/security.md"
  markdown = File.read(SECURITY_GUIDE_PATH)
  lines = markdown.lines
  walker = Amber::Markdown::Parser.parse(markdown).walker
  list_of_blocks = [] of String
  while step = walker.next
    node, entering = step
    next unless entering && node.fenced?
    next unless node.fence_language.split.first? == language
    # The Markdown parser also closes an unfinished fence at EOF.
    closing_line = lines[node.source_pos.last.first - 1]
    closing_line.strip.should start_with(node.fence_char * node.fence_length)
    list_of_blocks << node.text
  end
  list_of_blocks
end

private def check_security_example(source : String, arguments : Array(String)) : Nil
  rewritten = source.each_line.map do |line|
    line.strip == %(require "amber") ? %(require "./src/amber") : line
  end.join("\n")
  cache_dir = File.tempname("amber_security_guide_cache")
  Dir.mkdir(cache_dir)
  begin
    diagnostics = IO::Memory.new
    status = Process.run(
      FixtureCompiler.executable,
      arguments + ["--error-on-warnings", "--no-color", "--stdin-filename", "security_guide_example.cr"],
      chdir: SECURITY_GUIDE_ROOT,
      env: {"CRYSTAL_CACHE_DIR" => cache_dir, "AMBER_ENV" => "test"},
      input: IO::Memory.new(rewritten),
      output: diagnostics,
      error: diagnostics,
    )
    status.success?.should be_true, diagnostics.to_s
  ensure
    FileUtils.rm_rf(cache_dir)
  end
end

describe "Security newcomer guide (docs/guides/security.md, #2311)" do
  it "is linked from docs/README.md" do
    index = File.read(File.join(SECURITY_GUIDE_ROOT, "docs/README.md"))
    index.should contain("[Security](guides/security.md)")
    File.file?(SECURITY_GUIDE_PATH).should be_true
  end

  it "compiles every Crystal example without warnings" do
    list_of_blocks = security_guide_blocks("crystal")
    list_of_blocks.should_not be_empty
    list_of_blocks.first.lines.last.should eq "Amber::Server.start"
    list_of_blocks.each { |source| check_security_example(source, ["build", "--no-codegen"]) }
  end

  it "checks the CORS defaults and the example's extra token header" do
    example = security_guide_blocks("crystal").first? || fail "Missing Crystal opener"
    example.should contain("headers: %w[Content-Type X-CSRF-TOKEN]")
    defaults = Amber::Pipe::CORS.new
    defaults.methods.should eq %w[POST PUT PATCH DELETE]
    defaults.headers.should eq %w[Accept Content-Type]
    defaults.credentials.should be_false
    defaults.max_age.should eq 0_u32

    headers = HTTP::Headers{"Origin" => "https://app.example", "Access-Control-Request-Method" => "PUT"}
    response = create_request_and_return_io(defaults, HTTP::Request.new("OPTIONS", "/", headers))
    response.status_code.should eq 200
    response.headers["Access-Control-Allow-Origin"].should eq "*"
    response.headers["Access-Control-Max-Age"].should eq "0"
    response.headers["Access-Control-Expose-Headers"]?.should be_nil
    response.headers["Vary"]?.should be_nil
  end

  it "serves the form, accepts its session token and refuses a missing token with 403" do
    # Exercise the opener in isolation without binding the reader's port.
    example = security_guide_blocks("crystal").first? || fail "Missing Crystal opener"
    setup = example.lines
    setup.pop.should eq "Amber::Server.start"
    requests = <<-'CRYSTAL'
      require "./src/amber/testing/request_helpers"
      include Amber::Testing::RequestHelpers

      raise "Unexpected HSTS policy" unless Amber.settings.security_headers.strict_transport_security == "max-age=86400"
      raise "Unexpected trusted origins" unless Amber.settings.csrf.trusted_origins == ["http://127.0.0.1:3001"]
      form = get("/")
      raise "Expected the form" unless form.status_code == 200
      raise "Unexpected HSTS over HTTP" if form.headers.has_key?("Strict-Transport-Security")
      raise "Missing POST form" unless form.body.includes?(%(<form method="post" action="/">))
      raise "Missing Save button" unless form.body.includes?("<button>Save</button>")
      raise "Missing security headers" unless form.headers["X-Frame-Options"] == "DENY"
      field = form.body.match(/<input type="hidden" name="_csrf" value="([^"]+)"/) || raise "Missing CSRF field"
      headers = HTTP::Headers{
        "Cookie" => form.headers["Set-Cookie"].partition(';').first,
        "Content-Type" => "application/x-www-form-urlencoded",
        "Origin" => "http://127.0.0.1:3001",
        "Sec-Fetch-Site" => "same-site",
      }
      missing = post("/", nil, headers)
      raise "Expected 403 without a token" unless missing.status_code == 403 && missing.body == "CSRF check failed."
      wrong = post("/", "_csrf=wrong", headers)
      raise "Expected 403 for the wrong token" unless wrong.status_code == 403 && wrong.body == "CSRF check failed."
      saved = post("/", HTTP::Params.encode({"_csrf" => field[1]}), headers)
      raise "Expected the action to answer" unless saved.status_code == 200 && saved.body == "saved"
      raise "Missing CORS origin" unless saved.headers["Access-Control-Allow-Origin"] == headers["Origin"]
      raise "Missing credentials" unless saved.headers["Access-Control-Allow-Credentials"] == "true"
      headers["Origin"] = "http://127.0.0.1:3000"
      headers["Sec-Fetch-Site"] = "same-origin"
      headers["X-CSRF-TOKEN"] = field[1]
      raise "Expected the token header to work" unless post("/", nil, headers).status_code == 200
      unlisted = get("/", HTTP::Headers{"Origin" => "http://127.0.0.1:3002"})
      raise "Expected 403 for an unlisted origin" unless unlisted.status_code == 403 && unlisted.body == "403 Forbidden\n"
      CRYSTAL
    setup << requests
    check_security_example(setup.join("\n"), ["run"])
  end

  it "loads the HSTS policy and trusted origin from the YAML example through AppConfig" do
    list_of_blocks = security_guide_blocks("yaml")
    list_of_blocks.size.should eq 1_u8
    yaml = list_of_blocks.first
    parsed = YAML.parse(yaml)
    parsed.as_h.keys.map(&.as_s).sort.should eq %w[csrf security_headers server]
    parsed["server"].as_h.should be_empty
    config = Amber::Configuration::AppConfig.from_yaml(yaml)
    config.security_headers.strict_transport_security.should eq "max-age=86400"
    config.csrf.trusted_origins.should eq ["http://127.0.0.1:3001"]
  end
end
