require "../../spec_helper"

# Every limit of `ParamsConfig` with its type, its default, the smallest and
# largest value it accepts, and one step outside each. The numbers are written
# out here so a changed range fails. The type itself keeps a value below 0 from
# being assigned, so -1 is tried only through YAML and the environment.
private macro each_limit(&block)
  {% for row in [
                  {"max_array_index", UInt32, 100, 0, 1_000_000, -1, 1_000_001},
                  {"max_array_index_gap", UInt32, 32, 0, 1_000_000, -1, 1_000_001},
                  {"max_array_padding", UInt32, 1_000, 0, 10_000_000, -1, 10_000_001},
                  {"max_params", UInt32, 1_000, 1, 1_000_000, 0, 1_000_001},
                  {"max_nesting_depth", UInt16, 32, 1, 1_024, 0, 1_025},
                  {"max_key_bytes", UInt32, 1_024, 1, 1_048_576, 0, 1_048_577},
                  {"max_value_bytes", UInt32, 1_048_576, 1, 268_435_456, 0, 268_435_457},
                  {"max_form_body_bytes", UInt32, 8_388_608, 1, 1_073_741_824, 0, 1_073_741_825},
                  {"max_part_header_bytes", UInt32, 16_384, 1, 1_048_576, 0, 1_048_577},
                  {"max_websocket_message_bytes", UInt32, 2_097_152, 125, 1_073_741_824, 124, 1_073_741_825},
                  {"max_document_body_bytes", UInt32, 8_388_608, 1, 1_073_741_824, 0, 1_073_741_825},
                  {"max_multipart_body_bytes", UInt64, 134_217_728, 1, 68_719_476_736, 0, 68_719_476_737},
                  {"max_multipart_restore_bytes", UInt64, 8_388_608, 0, 68_719_476_736, -1, 68_719_476_737},
                  {"max_file_bytes", UInt32, 67_108_864, 1, 1_073_741_824, 0, 1_073_741_825},
                ] %}
    {{ block.body.stringify
         .gsub(/LIMIT_NAME/, row[0].stringify)
         .gsub(/LIMIT_VARIABLE/, ("AMBER_PARAMS_" + row[0].upcase).stringify)
         .gsub(/limit_property/, row[0])
         .gsub(/LIMIT_TYPE/, row[1].stringify)
         .gsub(/LIMIT_DEFAULT/, row[2].stringify)
         .gsub(/SMALLEST/, row[3].stringify)
         .gsub(/LARGEST/, row[4].stringify)
         .gsub(/ONE_BELOW/, row[5].stringify)
         .gsub(/ONE_ABOVE/, row[6].stringify)
         .id }}
  {% end %}
end

private def with_variable(name : String, value : String, &)
  previous = ENV[name]?
  ENV[name] = value
  begin
    yield
  ensure
    ENV[name] = previous
  end
end

private def configuration_error(& : ->) : Amber::Exceptions::ConfigurationError
  expect_raises(Amber::Exceptions::ConfigurationError) { yield }
end

module Amber::Configuration
  describe ParamsConfig do
    each_limit do
      describe LIMIT_NAME do
        smallest = SMALLEST.to_i64
        largest = LARGEST.to_i64
        range_error = "Configuration errors:\n  - params.#{LIMIT_NAME} must be between #{smallest} and #{largest}, got "

        it "is a LIMIT_TYPE that starts at LIMIT_DEFAULT" do
          default = ParamsConfig.new.limit_property
          typeof(default).should eq LIMIT_TYPE
          default.should eq LIMIT_DEFAULT
        end

        it "accepts the literals SMALLEST and LARGEST by assignment" do
          config = ParamsConfig.new
          config.limit_property = SMALLEST
          config.validate!
          config.limit_property.should eq SMALLEST
          config.limit_property = LARGEST
          config.validate!
          config.limit_property.should eq LARGEST
        end

        {% if ONE_BELOW >= 0 %}
          it "refuses ONE_BELOW by assignment" do
            config = ParamsConfig.new
            config.limit_property = ONE_BELOW
            configuration_error { config.validate! }.message.should eq "#{range_error}#{ONE_BELOW}"
          end
        {% end %}

        it "refuses ONE_ABOVE by assignment" do
          config = ParamsConfig.new
          config.limit_property = ONE_ABOVE
          configuration_error { config.validate! }.message.should eq "#{range_error}#{ONE_ABOVE}"
        end

        {smallest, largest}.each do |accepted|
          it "accepts #{accepted} from YAML and from the environment" do
            config = AppConfig.from_yaml("params:\n  #{LIMIT_NAME}: #{accepted}\n")
            config.validate!
            config.params.limit_property.should eq accepted

            with_variable(LIMIT_VARIABLE, accepted.to_s) do
              params = EnvOverride.apply_all(AppConfig.new).params
              params.validate!
              params.limit_property.should eq accepted
            end
          end
        end

        {-1_i64, ONE_BELOW.to_i64, ONE_ABOVE.to_i64}.to_a.uniq!.each do |refused|
          it "refuses #{refused} from YAML and from the environment" do
            yaml_error = configuration_error { AppConfig.from_yaml("params:\n  #{LIMIT_NAME}: #{refused}\n") }
            yaml_error.message.should eq "#{range_error}#{refused}"

            with_variable(LIMIT_VARIABLE, refused.to_s) do
              config = AppConfig.new
              configuration_error { EnvOverride.apply_all(config) }.message.should eq "#{range_error}#{refused}"
              config.params.limit_property.should eq LIMIT_DEFAULT
            end
          end
        end
      end
    end

    describe "a params section in YAML" do
      it "lists every refused limit at once, in one order however they are written" do
        error = configuration_error do
          AppConfig.from_yaml <<-YAML
            params:
              max_file_bytes: 0
              max_nesting_depth: 65536
              max_params: 4294967296
              max_array_index: -9223372036854775808
              max_multipart_body_bytes: 9223372036854775807
              max_key_bytes: 2048
            YAML
        end
        error.message.should eq <<-MESSAGE.chomp
          Configuration errors:
            - params.max_array_index must be between 0 and 1000000, got -9223372036854775808
            - params.max_params must be between 1 and 1000000, got 4294967296
            - params.max_nesting_depth must be between 1 and 1024, got 65536
            - params.max_multipart_body_bytes must be between 1 and 68719476736, got 9223372036854775807
            - params.max_file_bytes must be between 1 and 1073741824, got 0
          MESSAGE
      end

      it "reads one anchored number into limits of three types" do
        params = AppConfig.from_yaml(<<-YAML).params
          params:
            max_params: &shared 1000
            max_nesting_depth: *shared
            max_multipart_body_bytes: *shared
          YAML
        params.max_params.should eq 1_000
        params.max_nesting_depth.should eq 1_000
        params.max_multipart_body_bytes.should eq 1_000
      end

      it "reads a number anchored at an Int32 setting of another section" do
        config = AppConfig.from_yaml("mailer:\n  port: &shared 4000\nparams:\n  max_params: *shared\n")
        config.params.max_params.should eq 4_000
      end

      it "leaves its own anchor readable for an Int32 setting of another section" do
        config = AppConfig.from_yaml(<<-YAML)
          params:
            max_params: &shared 400
            max_multipart_body_bytes: *shared
          websockets:
            max_channels_per_socket: *shared
          YAML
        config.params.max_multipart_body_bytes.should eq 400
        config.websockets.max_channels_per_socket.should eq 400
      end

      it "leaves the anchor of a 64-bit limit readable for a setting that reads 64 bits" do
        config = AppConfig.from_yaml("params:\n  max_multipart_body_bytes: &shared 400\nserver:\n  port: *shared\n")
        config.server.port.should eq 400
      end

      it "ignores a number written for a setting it does not know" do
        AppConfig.from_yaml("params:\n  max_parms: 0\n").params.max_params.should eq 1_000
      end

      it "names the limit an anchored number is too large for" do
        error = configuration_error do
          AppConfig.from_yaml("params:\n  max_params: &shared 1025\n  max_nesting_depth: *shared\n")
        end
        error.message.should eq "Configuration errors:\n  - params.max_nesting_depth must be between 1 and 1024, got 1025"
      end

      it "keeps the default of a limit written without a value" do
        AppConfig.from_yaml("params:\n  max_params:\n").params.max_params.should eq 1_000
      end

      it "leaves a value that is no whole number to the YAML reader" do
        {"many", "1.5", "9223372036854775808"}.each do |written|
          expect_raises(YAML::ParseException, "Can't read Int64 at line 2, column 15") do
            AppConfig.from_yaml("params:\n  max_params: #{written}\n")
          end
        end
        expect_raises(YAML::ParseException, "Expected scalar, not sequence at line 2, column 15") do
          AppConfig.from_yaml("params:\n  max_params: [1]\n")
        end
        expect_raises(YAML::ParseException, "Expected mapping, not YAML::Nodes::Sequence at line 1, column 1") do
          ParamsConfig.from_yaml("[1]")
        end
      end

      it "reads back every limit it writes" do
        config = ParamsConfig.new
        config.max_nesting_depth = 1_024
        config.max_multipart_body_bytes = 68_719_476_736
        written = config.to_yaml
        written.should contain "max_nesting_depth: 1024\n"
        written.should contain "max_multipart_body_bytes: 68719476736\n"
        ParamsConfig.from_yaml(written).to_yaml.should eq written
      end
    end

    describe "AMBER_PARAMS_* variables" do
      it "lists every refused limit at once and still sets the others" do
        with_variable("AMBER_PARAMS_MAX_FILE_BYTES", "0") do
          with_variable("AMBER_PARAMS_MAX_NESTING_DEPTH", "65536") do
            with_variable("AMBER_PARAMS_MAX_PARAMS", "7") do
              params = ParamsConfig.new
              configuration_error { EnvOverride.apply_params(params) }.list_of_errors.should eq [
                "params.max_nesting_depth must be between 1 and 1024, got 65536",
                "params.max_file_bytes must be between 1 and 1073741824, got 0",
              ]
              params.max_params.should eq 7
            end
          end
        end
      end
    end
  end
end
