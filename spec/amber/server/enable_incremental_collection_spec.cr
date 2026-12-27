require "file_utils"
require "log/spec"
require "../../spec_helper"

{% skip_file if flag?(:gc_none) %}

{% if flag?(:darwin) %}
  describe Amber::Server::EnableIncrementalCollection do
    describe "#perform" do
      it "leaves the collector as it is on macOS and logs a warning" do
        Log.capture("amber.server", :warn) do |logs|
          Amber::Server::EnableIncrementalCollection.new(5).perform.should be_false
          logs.check(:warn, /server\.gc_incremental is ignored on macOS/)
        end
      end
    end
  end
{% else %}
  # Incremental mode cannot be turned off again, and bdwgc 8.2.12 refuses to
  # enable it if the startup heap has already reached 32,768 pages (128 MiB on
  # 4 KiB pages). Build each small standalone probe once per suite run so each
  # example runs in a fresh process unaffected by other spec files' top-level
  # allocations or log calls.
  private module IncrementalCollectionProbe
    FIXTURE_DIRECTORY = File.expand_path("../../fixtures/server", __DIR__)

    @@work_directory : String?
    @@binary_paths = {} of String => String

    def self.binary_path(fixture_name : String) : String
      @@binary_paths[fixture_name] ||= build(fixture_name)
    end

    private def self.build(fixture_name : String) : String
      work_directory = @@work_directory ||= File.tempname("amber-incremental-collection-probe").tap { |path| Dir.mkdir_p(path) }
      source = File.join(FIXTURE_DIRECTORY, "#{fixture_name}.cr")
      binary = File.join(work_directory, fixture_name)
      build_output = IO::Memory.new
      status = Process.run(
        FixtureCompiler.executable,
        ["build", "--no-debug", source, "-o", binary],
        output: build_output,
        error: build_output,
      )
      raise "#{source} did not compile:\n#{build_output}" unless status.success?
      binary
    end

    def self.cleanup : Nil
      if work_directory = @@work_directory
        FileUtils.rm_rf(work_directory)
        @@work_directory = nil
        @@binary_paths.clear
      end
    end
  end

  Spec.after_suite { IncrementalCollectionProbe.cleanup }

  describe Amber::Server::EnableIncrementalCollection do
    describe "#perform" do
      it "turns on incremental collection with the pause target, and the program keeps working" do
        output = IO::Memory.new
        logs = IO::Memory.new
        status = Process.run(
          IncrementalCollectionProbe.binary_path("enable_incremental_collection_probe"),
          ["5", "0"],
          env: {"GC_DISABLE_INCREMENTAL" => nil},
          output: output,
          error: logs,
        )
        status.success?.should be_true, logs.to_s
        output.to_s.should eq "incremental=true time_limit=5 strings=20000\n"
        logs.to_s.should contain "collector probe warning"
        logs.to_s.should_not contain "did not turn on incremental collection"
      end

      context "at the boundary: pause target 0 keeps the collector's own target" do
        it "keeps the collector's own pause target when the setting is 0" do
          output = IO::Memory.new
          logs = IO::Memory.new
          status = Process.run(
            IncrementalCollectionProbe.binary_path("enable_incremental_collection_probe"),
            ["0", "0"],
            env: {"GC_DISABLE_INCREMENTAL" => nil},
            output: output,
            error: logs,
          )
          status.success?.should be_true, logs.to_s
          output.to_s.should eq "incremental=true time_limit=#{LibAmberGC.get_time_limit} strings=20000\n"
          logs.to_s.should contain "collector probe warning"
          logs.to_s.should_not contain "did not turn on incremental collection"
        end
      end

      context "just past the boundary: collector declines incremental mode" do
        it "returns false, leaves the pause target unchanged, and logs a warning when GC_DISABLE_INCREMENTAL is set" do
          output = IO::Memory.new
          logs = IO::Memory.new
          status = Process.run(
            IncrementalCollectionProbe.binary_path("enable_incremental_collection_probe"),
            ["5", "0"],
            env: {"GC_DISABLE_INCREMENTAL" => "1"},
            output: output,
            error: logs,
          )
          status.success?.should be_true, logs.to_s
          output.to_s.should eq "incremental=false time_limit=#{LibAmberGC.get_time_limit} strings=20000\n"
          logs.to_s.should contain "collector probe warning"
          logs.to_s.should contain "server.gc_incremental did not turn on incremental collection"
          logs.to_s.should contain "heap size"
        end
      end

      # The cause of #2473: the collector counts its heap's pages first.
      context "at the boundary: the heap holds fewer than 32,768 pages of 4 KiB, or that many" do
        {% for heap_mib, is_incremental in {127 => true, 128 => false} %}
          it "answers {{is_incremental}} when the heap has reached {{heap_mib}} MiB before the call" do
            output = IO::Memory.new
            logs = IO::Memory.new
            status = Process.run(
              IncrementalCollectionProbe.binary_path("enable_incremental_collection_probe"),
              ["0", "{{heap_mib}}"],
              env: {"GC_DISABLE_INCREMENTAL" => nil},
              output: output,
              error: logs,
            )
            status.success?.should be_true, logs.to_s
            output.to_s.should eq "incremental={{is_incremental}} time_limit=#{LibAmberGC.get_time_limit} strings=20000\n"
            logs.to_s.includes?("did not turn on incremental collection").should eq {{!is_incremental}}
          end
        {% end %}
      end
    end
  end

  # 128 MiB is 32,768 pages of 4 KiB: the first size at which bdwgc 8.2.12
  # refuses incremental mode when the heap has grown beforehand.
  describe Amber::Server::ApplyCollectorSettings do
    describe "#perform with gc_incremental on" do
      {% for starting_heap_mib in [0, 127, 128, 256] %}
        it "runs incrementally with gc_initial_heap_mib at {{starting_heap_mib}}, and the heap reaches that size" do
          output = IO::Memory.new
          logs = IO::Memory.new
          status = Process.run(
            IncrementalCollectionProbe.binary_path("apply_collector_settings_probe"),
            ["{{starting_heap_mib}}"],
            env: {"GC_DISABLE_INCREMENTAL" => nil},
            output: output,
            error: logs,
          )
          status.success?.should be_true, logs.to_s
          output.to_s.should eq "incremental=true starting_heap_reached=true\n"
          logs.to_s.should_not contain "did not turn on incremental collection"
        end
      {% end %}
    end
  end
{% end %}
