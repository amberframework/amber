require "../../spec_helper"

# Loads settings from an environment file whose `name` is *app_name*, written
# as a YAML scalar by the YAML library, so the file itself is always valid.
private def settings_for_app_name(app_name : String) : Amber::Environment::Settings
  config_directory = File.tempname("amber-loader-app-name")
  Dir.mkdir_p(config_directory)
  environment_file = File.join(config_directory, "development.yml")
  File.write(environment_file, {"name" => app_name, "server" => {"port" => 3000}}.to_yaml)
  Amber::Environment::Loader.new("development", config_directory).settings
ensure
  File.delete?(environment_file) if environment_file
  Dir.delete(config_directory) if config_directory && Dir.exists?(config_directory)
end

module Amber::Environment
  describe Loader do
    describe "an app name with YAML syntax in it" do
      it "sets no other setting through a line break in the name" do
        settings = settings_for_app_name("MyApp\nauto_reload: true")

        settings.auto_reload?.should be_false
        settings.name.should eq "MyApp\nauto_reload: true"
      end

      it "sets no other setting through any injected top-level key" do
        settings = settings_for_app_name("MyApp\nport: 1\nhost: attacker.example\nsecret_key_base: injected")

        settings.port.should eq 3000
        settings.host.should_not eq "attacker.example"
        settings.secret_key_base.should_not eq "injected"
      end

      {
        "My App: Staging",
        "Shop #1",
        "{braces}",
        "[brackets]",
        "*alias",
        "&anchor",
        "- dash",
        "'single' and \"double\" quotes",
        "trailing colon:",
        "percent % and @ at",
        "",
        "true",
        "123",
        "null",
        "tab\tseparated",
      }.each do |app_name|
        it "keeps the name #{app_name.inspect} exactly" do
          settings_for_app_name(app_name).name.should eq app_name
        end
      end
    end
  end
end
