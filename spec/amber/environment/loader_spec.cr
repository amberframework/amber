require "../../spec_helper"

module Amber::Environment
  describe Loader do
    Dir.cd CURRENT_DIR

    it "raises error for non existent environment settings" do
      directory = File.expand_path("./spec/support/config")
      error = expect_raises Amber::Exceptions::Environment,
        "Environment file not found for unknown: looked for #{directory}/unknown.yml and #{directory}/.unknown.enc" do
        Loader.new("unknown", "./spec/support/config/")
      end
      error.yml_path.should eq("#{directory}/unknown.yml")
      error.enc_path.should eq("#{directory}/.unknown.enc")
    end

    it "load settings from YAML file" do
      environment = Loader.new(:fake_env, "./spec/support/config/")
      environment.settings.should be_a Amber::Environment::Settings
    end

    it "loads encrypted YAML settings" do
      environment = Loader.new(:production, "./spec/support/config/")
      environment.settings.should be_a Amber::Environment::Settings
    end
  end
end
