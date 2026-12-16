require "./environment/**"
require "./support/file_encryptor"

module Amber::Environment
  alias EnvType = String | Symbol

  macro included
    class_property path : String = "./config/environments/"
    @@settings : Settings?

    # Loads and caches the environment settings. If both configuration files
    # are missing, warns with the absolute YAML path and caches the defaults.
    def self.settings : Amber::Environment::Settings
      @@settings ||= Loader.new(env.to_s, path).settings
    rescue Amber::Exceptions::Environment
      ::Log.for(Amber::Environment).warn do
        attempted_path = File.expand_path("#{path}/#{env}.yml")
        "Environment file missing for #{env} at #{attempted_path}. Using default settings."
      end
      default_settings = Settings.from_yaml("default: settings")
      Amber::Configuration::EnvOverride.fill_secret_key_base(default_settings)
      @@settings = default_settings
    end

    # Returns true once `settings` has been loaded. Sections registered after
    # this point are missing from the loaded settings.
    def self.settings_loaded? : Bool
      !@@settings.nil?
    end

    def self.env=(env : EnvType)
      @@env = Env.new(env.to_s)
      @@settings = Loader.new(env, path).settings
    end

    def self.env
      @@env ||= Env.new
    end
  end
end
