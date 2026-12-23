# frozen_string_literal: true

# Packs a small folder, serves the archive from a local web server and fetches it with the real scripts.
#   ruby benchmarks/digitalocean/round28/harness/test/raw_results_test.rb
require "minitest/autorun"
require "fileutils"
require "open3"
require "rbconfig"
require "socket"
require "tmpdir"
require_relative "../raw_results"

class RawResultsTest < Minitest::Test
  ROOT = File.expand_path("../../../../..", __dir__)
  FOLDER = "benchmarks/digitalocean/round28"
  SCRIPTS = %w[raw_results.rb pack_raw_results.rb fetch_raw_results.rb].freeze
  LONG_PATH = "AC1/ac1-202612032002/#{"cell-" * 15}/pair1-run1/handshake/load.json" # over ustar's 100-byte name
  RAW_FILES = {
    "AC1/ac1-202612032002/empty.log" => "",
    LONG_PATH => "{\"requestsPerSec\": 4732}\n",
    "AC1/summary.json" => (0..255).map(&:chr).join.b * 40,
    "attempts/AC0-attempt1/run.log" => "stopped\n"
  }.freeze
  KEPT_FILES = {"AC1/RESULTS.md" => "# AC1\n", "AC1/table.rb" => "p 1\n", "frameworks/reference/reply.json" => "{}\n"}.freeze

  def setup
    @tmp = Dir.mktmpdir
    @round28 = File.join(@tmp, FOLDER)
    FileUtils.mkdir_p(File.join(@round28, "harness"))
    SCRIPTS.each { |name| FileUtils.cp(File.expand_path("../#{name}", __dir__), File.join(@round28, "harness")) }
    RAW_FILES.merge(KEPT_FILES).each { |path, contents| put(path, contents) }
    File.chmod(0o755, File.join(@round28, "attempts/AC0-attempt1/run.log"))
    git("init", "-q")
    git("add", "-A")
    git("-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false", "commit", "-qm", "Results",
        env: {"GIT_AUTHOR_DATE" => "1796322539 +0000", "GIT_COMMITTER_DATE" => "1796322539 +0000"})
    pack("HEAD", "out")
    @archive = File.join(@tmp, "out", "round28-raw-results.tar.gz")
    RAW_FILES.each_key { |path| File.delete(File.join(@round28, path)) }
  end

  def teardown
    @server&.close
    @server_thread&.join
    FileUtils.rm_rf(@tmp)
  end

  # ---- packing

  def test_the_archive_and_the_manifest_hold_every_raw_file_and_no_other
    assert_equal RAW_FILES.keys.sort, archive_names
    manifest = Zlib::GzipReader.open(harness("raw_results.sha256.gz"), &:read)
    assert_equal RAW_FILES.sort.map { |path, contents| "#{Digest::SHA256.hexdigest(contents)}  #{path}\n" }.join, manifest
    assert_equal({"url" => "https://github.com/amberframework/amber/releases/download/v2.0.0-beta.24/round28-raw-results.tar.gz",
                  "sha256" => Digest::SHA256.file(@archive).hexdigest, "bytes" => File.size(@archive),
                  "tar_sha256" => Digest::SHA256.hexdigest(Zlib::GzipReader.open(@archive, &:read)), "zlib_version" => Zlib.zlib_version,
                  "files" => 4, "file_bytes" => RAW_FILES.values.sum(&:bytesize),
                  "source_commit" => git("rev-parse", "HEAD").strip, "source_tree" => git("rev-parse", "HEAD:#{FOLDER}").strip}, lock)
  end

  def test_packing_the_same_commit_again_gives_the_same_bytes
    before = [@archive, harness("raw_results.lock.json"), harness("raw_results.sha256.gz")].map { |path| File.binread(path) }
    sleep 1.1 # gzip and tar store whole seconds
    pack("HEAD", "again")
    after = [File.join(@tmp, "again/round28-raw-results.tar.gz"), harness("raw_results.lock.json"), harness("raw_results.sha256.gz")]
    assert_equal before, after.map { |path| File.binread(path) }
  end

  def test_a_commit_with_exactly_one_raw_file_is_packed
    git("rm", "-q", "-r", "--cached", "#{FOLDER}/AC1/ac1-202612032002", "#{FOLDER}/attempts")
    git("-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false", "commit", "-qm", "One")
    pack("HEAD", "one")
    @archive = File.join(@tmp, "one", "round28-raw-results.tar.gz")
    contents = RAW_FILES.fetch("AC1/summary.json")
    assert_equal ["AC1/summary.json"], archive_names
    assert_equal "#{Digest::SHA256.hexdigest(contents)}  AC1/summary.json\n", Zlib::GzipReader.open(harness("raw_results.sha256.gz"), &:read)
    assert_equal [1, contents.bytesize, Digest::SHA256.file(@archive).hexdigest], lock.values_at("files", "file_bytes", "sha256")
  end

  def test_a_commit_without_raw_results_is_refused
    git("rm", "-q", "-r", "--cached", "#{FOLDER}/AC1/summary.json", "#{FOLDER}/AC1/ac1-202612032002", "#{FOLDER}/attempts")
    git("-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false", "commit", "-qm", "Move")
    _, error, status = ruby("pack_raw_results.rb", "HEAD", File.join(@tmp, "none"))
    assert_equal [1, "#{git("rev-parse", "HEAD").strip} holds no raw results in #{FOLDER}\n"], [status.exitstatus, error]
  end

  # ---- fetching

  def test_a_good_archive_is_restored_to_its_paths_from_a_web_server
    output, error, status = fetch("--from", serve(File.binread(@archive)))
    assert_equal ["4 files written, 0 already in place\n", "", 0], [output, error, status.exitstatus]
    assert_equal RAW_FILES.merge(KEPT_FILES), results
    assert File.executable?(File.join(@round28, "attempts/AC0-attempt1/run.log"))
    refute File.executable?(File.join(@round28, "AC1/summary.json"))
  end

  def test_the_default_source_is_the_url_in_the_lock
    write_lock("url" => serve(File.binread(@archive)))
    output, error, status = fetch
    assert_equal ["4 files written, 0 already in place\n", "", 0], [output, error, status.exitstatus]
  end

  def test_a_local_file_is_restored_and_a_second_run_writes_nothing
    assert_equal "4 files written, 0 already in place\n", fetch("--from", @archive).first
    assert_equal "0 files written, 4 already in place\n", fetch("--from", @archive).first
    assert_equal RAW_FILES.merge(KEPT_FILES), results
  end

  def test_a_run_after_an_interruption_writes_the_rest
    put("AC1/ac1-202612032002/empty.log", "")
    put("AC1/summary.json.part", "half")
    assert_equal "3 files written, 1 already in place\n", fetch("--from", @archive).first
    assert_equal RAW_FILES.merge(KEPT_FILES), results
  end

  def test_one_changed_byte_is_refused_with_both_hashes_and_nothing_written
    good = File.binread(@archive)
    [0, good.bytesize / 2, good.bytesize - 1].each do |position|
      changed = good.dup
      changed.setbyte(position, changed.getbyte(position) ^ 1)
      assert_refused changed, serve(changed)
    end
  end

  def test_a_truncated_download_is_refused_with_both_hashes_and_nothing_written
    good = File.binread(@archive)
    [0, 1, good.bytesize - 1].each do |size|
      assert_refused good[0, size], serve(good[0, size], content_length: good.bytesize)
    end
  end

  def test_one_byte_too_many_is_refused
    longer = File.binread(@archive) + "\0"
    assert_refused longer, serve(longer)
  end

  def test_a_file_missing_from_the_archive_is_named_and_nothing_is_written
    manifest = harness("raw_results.sha256.gz")
    text = Zlib::GzipReader.open(manifest, &:read)
    Zlib::GzipWriter.open(manifest) { |gzip| gzip.write(text + "#{"0" * 64}  AC1/zz.json\n") }
    assert_disagreement "\n  missing from the archive: AC1/zz.json"
  end

  def test_an_unlisted_file_and_other_content_are_named_and_nothing_is_written
    manifest = harness("raw_results.sha256.gz")
    lines = Zlib::GzipReader.open(manifest, &:readlines)
    changed = lines.reject { |line| line.include?("run.log") }
    changed = changed.map { |line| line.include?("AC1/summary.json") ? "#{"0" * 64}  AC1/summary.json\n" : line }
    Zlib::GzipWriter.open(manifest) { |gzip| gzip.write(changed.join) }
    assert_disagreement "\n  not in the manifest: attempts/AC0-attempt1/run.log\n  other content: AC1/summary.json"
  end

  def test_a_manifest_line_outside_the_result_folders_is_refused
    ["AC1/../../../escape.json", "/AC1/x.json", "harness/tools.lock.json", "AC1/RESULTS.md"].each do |path|
      line = "#{"0" * 64}  #{path}\n"
      Zlib::GzipWriter.open(harness("raw_results.sha256.gz")) { |gzip| gzip.write(line) }
      _, error, status = fetch("--from", @archive)
      assert_equal [1, "raw_results.sha256.gz: not a raw result line: #{line.inspect}\n"], [status.exitstatus, error]
    end
  end

  def test_a_file_in_place_with_other_content_is_kept
    put("AC1/summary.json", "mine")
    _, error, status = fetch("--from", @archive)
    target = File.join(File.realpath(@round28), "AC1/summary.json")
    assert_equal [1, "#{target} differs from the archive; nothing was written. Move or delete it, then run this again.\n"],
                 [status.exitstatus, error]
    assert_equal KEPT_FILES.merge("AC1/summary.json" => "mine"), results
  end

  def test_a_missing_archive_is_refused
    _, error, status = fetch("--from", File.join(@tmp, "absent.tar.gz"))
    assert_equal [1, KEPT_FILES], [status.exitstatus, results]
    assert_match(/\ANo such file or directory .*absent\.tar\.gz\n\z/, error)

    url = serve("", status: "404 Not Found")
    _, error, status = fetch("--from", url)
    assert_equal [1, "HTTP 404 from #{url}\n", KEPT_FILES], [status.exitstatus, error, results]
  end

  def test_five_redirects_are_followed_and_a_sixth_is_refused
    url = serve(File.binread(@archive), redirects: 5)
    assert_equal "4 files written, 0 already in place\n", fetch("--from", url).first

    url = serve(File.binread(@archive), redirects: 6)
    _, error, status = fetch("--from", url)
    assert_equal [1, "more than 5 redirects from #{url}\n"], [status.exitstatus, error]
  end

  def test_an_unknown_argument_shows_the_usage
    [["--from"], ["--into", "x"], %w[a b c]].each do |arguments|
      _, error, status = fetch(*arguments)
      assert_equal [1, "usage: fetch_raw_results.rb [--from URL_OR_FILE]\n"], [status.exitstatus, error]
    end
  end

  # ---- this repository

  def test_the_committed_lock_and_manifest_agree
    manifest = RawResults.manifest
    assert_equal RawResults.lock.fetch("files"), manifest.size
    assert_equal manifest.keys.sort, manifest.keys
  end

  def test_git_tracks_no_raw_file_and_ignores_every_one
    tracked = repository_files(FOLDER).map { |path| path.delete_prefix("#{FOLDER}/") }
    assert_equal [], tracked.select { |path| RawResults.raw?(path) }

    paths = (RawResults.manifest.keys + tracked).map { |path| "#{FOLDER}/#{path}" }
    ignored, = Open3.capture2("git", "-C", ROOT, "check-ignore", "--no-index", "-z", "--stdin", stdin_data: paths.join("\0"))
    assert_equal RawResults.manifest.keys, ignored.split("\0").map { |path| path.delete_prefix("#{FOLDER}/") }
  end

  # A mention is a repository path in text, or a relative link inside the folder's Markdown.
  def test_every_mention_of_the_folder_leads_to_a_file_or_a_fetched_result
    tracked = repository_files
    known = (tracked + RawResults.manifest.keys.map { |path| "#{FOLDER}/#{path}" }).flat_map { |path| with_parents(path) }.uniq
    outside = tracked.reject { |path| path.start_with?("#{FOLDER}/", "RELEASE_NOTES", "CHANGELOG") }.flat_map do |path|
      text = File.binread(File.join(ROOT, path))
      text.scan(%r{(?<!/)#{FOLDER}(?:/[A-Za-z0-9_.-]+)*}o).map { |mention| [path, mention.chomp(".")] }
    end
    inside = tracked.select { |path| path.start_with?("#{FOLDER}/") && path.end_with?(".md") }.flat_map do |path|
      File.read(File.join(ROOT, path)).scan(/\]\(([^)#:\s]+)(?:#[^)]*)?\)/).map do |(link)|
        [path, File.expand_path(link, "/#{File.dirname(path)}").delete_prefix("/")]
      end
    end
    assert_includes outside, ["README.md", "#{FOLDER}/AC6/RESULTS.md"]
    assert_includes inside, ["#{FOLDER}/AC6/RESULTS.md", "#{FOLDER}/harness/README.md"]
    assert_equal [], (outside + inside).reject { |_, mention| known.include?(mention) }
  end

  private

  def put(path, contents)
    target = File.join(@round28, path)
    FileUtils.mkdir_p(File.dirname(target))
    File.binwrite(target, contents)
  end

  def harness(name)
    File.join(@round28, "harness", name)
  end

  # The fixture's files outside harness/, path => contents.
  def results
    Dir.glob("**/*", base: @round28).select { |path| File.file?(File.join(@round28, path)) && !path.start_with?("harness/") }
       .to_h { |path| [path, File.binread(File.join(@round28, path))] }
  end

  def lock
    JSON.parse(File.read(harness("raw_results.lock.json")))
  end

  def write_lock(changes)
    File.write(harness("raw_results.lock.json"), JSON.generate(lock.merge(changes)))
  end

  def archive_names
    output, status = Open3.capture2("tar", "-tzf", @archive)
    assert status.success?
    output.lines(chomp: true)
  end

  def git(*arguments, env: {})
    output, status = Open3.capture2(env, "git", "-C", @tmp, *arguments)
    assert status.success?, "git #{arguments.join(" ")}"
    output
  end

  def ruby(script, *arguments)
    Open3.capture3(RbConfig.ruby, harness(script), *arguments)
  end

  def pack(commit, out)
    _, error, status = ruby("pack_raw_results.rb", commit, File.join(@tmp, out))
    assert status.success?, error
  end

  def fetch(*arguments)
    ruby("fetch_raw_results.rb", *arguments)
  end

  def assert_refused(bytes, url)
    output, error, status = fetch("--from", url)
    assert_equal ["", <<~MESSAGE, 1], [output, error, status.exitstatus]
      #{url} is not the archive this checkout names; nothing was written.
        expected SHA-256 #{Digest::SHA256.file(@archive).hexdigest} (#{File.size(@archive)} bytes)
        actual SHA-256   #{Digest::SHA256.hexdigest(bytes)} (#{bytes.bytesize} bytes)
    MESSAGE
    assert_equal KEPT_FILES, results
  end

  def assert_disagreement(details)
    _, error, status = fetch("--from", @archive)
    assert_equal [1, "the archive and raw_results.sha256.gz disagree; nothing was written.#{details}\n"], [status.exitstatus, error]
    assert_equal KEPT_FILES, results
  end

  # Answers every request with `body`, after `redirects` redirects. A `content_length` above the body's
  # size makes the connection close early, as an interrupted download does.
  def serve(body, status: "200 OK", content_length: body.bytesize, redirects: 0)
    @server&.close
    @server_thread&.join
    @server = TCPServer.new("127.0.0.1", 0)
    base = "http://127.0.0.1:#{@server.addr[1]}"
    @server_thread = Thread.new(@server) do |server|
      loop do
        client = server.accept
        hop = client.gets.to_s[%r{/(\d+)/archive}, 1].to_i
        nil until client.gets.to_s.strip.empty?
        if hop < redirects
          client.write("HTTP/1.1 302 Found\r\nLocation: /#{hop + 1}/archive\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        else
          client.write("HTTP/1.1 #{status}\r\nContent-Length: #{content_length}\r\nConnection: close\r\n\r\n", body)
        end
        client.close
      end
    rescue IOError, Errno::EBADF
      nil # closed by the test
    end
    "#{base}/0/archive"
  end

  def repository_files(folder = ".")
    output, status = Open3.capture2("git", "-C", ROOT, "ls-files", "-z", "--", folder)
    assert status.success?
    output.split("\0")
  end

  def with_parents(path)
    parts = path.split("/")
    (1..parts.size).map { |count| parts.first(count).join("/") }
  end
end
