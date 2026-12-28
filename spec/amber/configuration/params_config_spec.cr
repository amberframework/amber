require "../../spec_helper"
require "file_utils"

module Amber::Configuration
  describe ParamsConfig do
    describe "defaults" do
      it "bounds every parameter dimension" do
        config = ParamsConfig.new
        {config.max_array_index, config.max_array_index_gap}.should eq({100, 32})
        config.max_part_header_bytes.should eq 16_384
        config.max_array_padding.should eq 1_000
        config.max_params.should eq 1_000
        config.max_nesting_depth.should eq 32
        config.max_key_bytes.should eq 1_024
        config.max_value_bytes.should eq 1_048_576
        config.max_form_body_bytes.should eq 8_388_608
        config.max_multipart_body_bytes.should eq 134_217_728
        config.max_file_bytes.should eq 67_108_864
        config.max_document_body_bytes.should eq 8_388_608
        config.max_multipart_restore_bytes.should eq 8_388_608
      end

      it "refuses encoded request bodies" do
        ParamsConfig.new.accepts_encoded_request_bodies?.should be_false
      end
    end

    describe "YAML deserialization" do
      it "reads the params section of an application config" do
        config = AppConfig.from_yaml("params:\n  max_array_index: 250\n")
        config.params.max_array_index.should eq 250
        config.params.max_params.should eq 1_000
      end

      it "reads accepts_encoded_request_bodies from the params section" do
        config = AppConfig.from_yaml("params:\n  accepts_encoded_request_bodies: true\n")
        config.params.accepts_encoded_request_bodies?.should be_true
      end
    end

    describe "#validate!" do
      it "accepts the defaults" do
        ParamsConfig.new.validate!
      end

      it "rejects values outside each range, including type maximums" do
        config = ParamsConfig.new
        config.max_array_index_gap = UInt32::MAX
        config.max_nesting_depth = UInt16::MAX
        config.max_multipart_body_bytes = UInt64::MAX

        error = expect_raises(Amber::Exceptions::ConfigurationError) do
          config.validate!
        end
        error.list_of_errors.size.should eq 3
        error.message.should eq <<-MESSAGE.chomp
          Configuration errors:
            - params.max_array_index_gap must be between 0 and 1000000, got 4294967295
            - params.max_nesting_depth must be between 1 and 1024, got 65535
            - params.max_multipart_body_bytes must be between 1 and 68719476736, got 18446744073709551615
          MESSAGE
      end

      it "accepts 0 for max_multipart_restore_bytes, which turns the body copy off" do
        config = ParamsConfig.new
        config.max_multipart_restore_bytes = 0
        config.validate!

        error = expect_raises(Amber::Exceptions::ConfigurationError) do
          AppConfig.from_yaml("params:\n  max_multipart_restore_bytes: -1\n")
        end
        error.message.should eq "Configuration errors:\n  - params.max_multipart_restore_bytes must be between 0 and 68719476736, got -1"
      end

      it "rejects a limit below 1" do
        config = ParamsConfig.new
        config.max_params = 0

        expect_raises(Amber::Exceptions::ConfigurationError, /params.max_params/) do
          config.validate!
        end
      end
    end

    describe "environment overrides" do
      it "reads AMBER_PARAMS_ACCEPTS_ENCODED_REQUEST_BODIES" do
        ENV["AMBER_PARAMS_ACCEPTS_ENCODED_REQUEST_BODIES"] = "true"
        begin
          config = EnvOverride.apply_all(AppConfig.new)
          config.params.accepts_encoded_request_bodies?.should be_true
        ensure
          ENV.delete("AMBER_PARAMS_ACCEPTS_ENCODED_REQUEST_BODIES")
        end
      end

      it "reads AMBER_PARAMS_MAX_ARRAY_INDEX" do
        ENV["AMBER_PARAMS_MAX_ARRAY_INDEX"] = "7"
        begin
          config = EnvOverride.apply_all(AppConfig.new)
          config.params.max_array_index.should eq 7
        ensure
          ENV.delete("AMBER_PARAMS_MAX_ARRAY_INDEX")
        end
      end

      it "reads AMBER_PARAMS_MAX_MULTIPART_RESTORE_BYTES" do
        ENV["AMBER_PARAMS_MAX_MULTIPART_RESTORE_BYTES"] = "0"
        begin
          config = EnvOverride.apply_all(AppConfig.new)
          config.params.max_multipart_restore_bytes.should eq 0
        ensure
          ENV.delete("AMBER_PARAMS_MAX_MULTIPART_RESTORE_BYTES")
        end
      end
    end

    describe "loading" do
      it "validates the effective V2 configuration at load time" do
        dir = File.tempname("amber-params-v2")
        Dir.mkdir_p(dir)
        File.write(File.join(dir, "params_test.yml"), "server:\n  port: 3000\nparams:\n  max_params: 0\n")
        begin
          expect_raises(Amber::Exceptions::ConfigurationError, /params.max_params/) do
            Amber::Environment::Loader.new(:params_test, dir).settings
          end
        ensure
          FileUtils.rm_rf(dir)
        end
      end

      it "carries params and AMBER_PARAMS_* overrides through the V1 settings path" do
        dir = File.tempname("amber-params-v1")
        Dir.mkdir_p(dir)
        File.write(File.join(dir, "params_test.yml"), "name: v1_app\nparams:\n  max_params: 50\n")
        ENV["AMBER_PARAMS_MAX_ARRAY_INDEX"] = "5"
        begin
          settings = Amber::Environment::Loader.new(:params_test, dir).settings
          settings.params.max_params.should eq 50
          settings.params.max_array_index.should eq 5
        ensure
          ENV.delete("AMBER_PARAMS_MAX_ARRAY_INDEX")
          FileUtils.rm_rf(dir)
        end
      end
    end
  end
end
