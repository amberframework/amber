require "file_utils"
require "json"

# Compiles spec/fixtures/tls/https_app.cr, which requires "amber/tls", with
# the given flags and runs it: it serves HTTPS through Amber::TLS::Backend
# with a chain spec/fixtures/tls/make_spec_chain.sh makes, fetches its own page over TLS 1.3, and delivers mail
# over STARTTLS and implicit TLS to spec mail servers.
module HTTPSAppProbe
  FIXTURE_DIRECTORY = File.expand_path("../fixtures/tls", __DIR__)

  record Outcome, status : Process::Status, output : String do
    def value_for(key : String) : String?
      output.each_line do |line|
        line_key, separator, value = line.partition('=')
        return value if separator == "=" && line_key == key
      end
    end

    # The lines of the mail conversation *key*, as the fixture's
    # `RecordingMailServer` wrote them down.
    def lines_for(key : String) : Array(String)
      lines = value_for("#{key}_lines") || raise "the fixture printed no conversation named #{key}"
      Array(String).from_json(lines)
    end
  end

  # Builds the pair once. The fallback binary also plays the older SMTP
  # server for both builds, so the default client stays free of libssl.
  private class_getter outcomes : Hash(String, Outcome) { build_and_run }

  def self.outcome(flags : String = "") : Outcome
    outcomes[flags]
  end

  private def self.compile(binary : String, flags : String) : Nil
    source = File.join(FIXTURE_DIRECTORY, "https_app.cr")

    build_output = IO::Memory.new
    arguments = ["build", "--no-debug", source, "-o", binary]
    arguments << flags unless flags.empty?
    build = Process.run(FixtureCompiler.executable, arguments, output: build_output, error: build_output)
    raise "#{source} did not compile with '#{flags}':\n#{build_output}" unless build.success?
  end

  private def self.build_and_run : Hash(String, Outcome)
    work_directory = File.tempname("amber-https-app")
    Dir.mkdir_p(work_directory)
    fallback = File.join(work_directory, "fallback")
    binaries = {"" => File.join(work_directory, "default"), "-Duse_openssl" => fallback}
    binaries.each { |flags, binary| compile(binary, flags) }

    # A fresh chain for each run, so no private key is committed.
    chain_directory = File.join(work_directory, "chain")
    Dir.mkdir_p(chain_directory)
    chain_output = IO::Memory.new
    made = Process.run("/bin/bash", [File.join(FIXTURE_DIRECTORY, "make_spec_chain.sh"), chain_directory], output: chain_output, error: chain_output)
    raise "make_spec_chain.sh failed:\n#{chain_output}" unless made.success?

    binaries.transform_values do |binary|
      run_output = IO::Memory.new
      status = Process.run(binary, [chain_directory, fallback], env: {"AMBER_ENV" => nil}, chdir: work_directory,
        output: run_output, error: run_output)
      Outcome.new(status, run_output.to_s)
    end
  ensure
    FileUtils.rm_rf(work_directory) if work_directory
  end
end
