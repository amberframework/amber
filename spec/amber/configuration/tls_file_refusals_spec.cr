require "../../spec_helper"
require "../../support/tls_file_pairs"

describe Amber::Configuration::SSLConfig do
  describe ".list_of_file_refusals" do
    it "accepts two paths and neither file" do
      Amber::Configuration::SSLConfig.list_of_file_refusals("one path", "another path").should be_empty
      Amber::Configuration::SSLConfig.list_of_file_refusals(nil, nil).should be_empty
    end

    context "at the boundary: a path of one character" do
      it "accepts it for both files" do
        Amber::Configuration::SSLConfig.list_of_file_refusals("k", "c").should be_empty
      end
    end

    context "just past the boundary: one file without a path" do
      TLSFilePairs.each("one path", "another path") do |name, key_file, cert_file|
        it "names each file without a path for #{name}" do
          Amber::Configuration::SSLConfig.list_of_file_refusals(key_file, cert_file).should eq TLSFilePairs.expected_refusals(name)
        end
      end

      it "is what #validate! raises" do
        config = Amber::Configuration::SSLConfig.new
        config.key_file = "one path"
        expect_raises(Amber::Exceptions::ConfigurationError, "server.ssl.cert_file is not set") { config.validate! }
      end
    end
  end
end
