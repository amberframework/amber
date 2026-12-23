require "./environment/**"
require "./support/file_encryptor"

module Amber::Environment
  alias EnvType = String | Symbol

  # The configuration directory when `AMBER_ROOT` is unset: relative to the
  # working directory.
  WORKING_DIRECTORY_PATH = "./config/environments/"

  # The environments that start on the default settings, with one warning,
  # when their environment file is missing. Every other environment refuses.
  LIST_OF_FALLBACK_ENVIRONMENTS = {"development", "test"}

  # Returns the value of the `AMBER_ROOT` environment variable, or nil when
  # it is unset: the application root that `config_directory` and
  # `Amber::Support::FileEncryptor.list_of_key_file_paths` resolve from.
  # This is the one place Amber reads `AMBER_ROOT`, as `Env` is for
  # `AMBER_ENV`: the maintainer chose a process variable for it (#2129).
  def self.amber_root : String?
    ENV["AMBER_ROOT"]?
  end

  # Returns the configuration directory for *amber_root*, the value of the
  # `AMBER_ROOT` environment variable: `<AMBER_ROOT>/config/environments`
  # (a relative root is expanded against the working directory), or
  # `WORKING_DIRECTORY_PATH` when *amber_root* is `nil`.
  #
  # Raises `Amber::Exceptions::AmberRootNotReadable` when *amber_root* is set
  # (an empty string included) but is not a directory the process can enter
  # and read, including a path it cannot look up at all (a parent it may not
  # search, a symlink loop).
  def self.config_directory(amber_root : String?) : String
    return WORKING_DIRECTORY_PATH if amber_root.nil?

    unless usable_directory?(amber_root)
      raise Amber::Exceptions::AmberRootNotReadable.new(amber_root)
    end
    File.join(File.expand_path(amber_root), "config", "environments")
  end

  # Returns true when *path* names a directory the process can both enter
  # (search permission, needed to open the files in it by name) and read. A
  # path whose lookup fails (`Dir.exists?` raises for errors other than "not
  # found", such as permission denied on a parent or a symlink loop) is not.
  private def self.usable_directory?(path : String) : Bool
    Dir.exists?(path) && File::Info.readable?(path) && File::Info.executable?(path)
  rescue File::Error
    false
  end

  macro included
    @@path : String?
    @@settings : Settings?

    # The directory that holds the environment files. Unless it was assigned
    # with `path=`, the first read resolves it from `AMBER_ROOT` with
    # `Amber::Environment.config_directory`, so it raises
    # `Amber::Exceptions::AmberRootNotReadable` for an unusable `AMBER_ROOT`.
    def self.path : String
      @@path ||= Amber::Environment.config_directory(Amber::Environment.amber_root)
    end

    # Sets the directory that holds the environment files. An assigned path
    # wins over `AMBER_ROOT` and the working directory.
    def self.path=(path : String) : String
      @@path = path
    end

    # Loads and caches the environment settings from `path`. When both
    # `<env>.yml` and `.<env>.enc` are missing, `development` and `test` log
    # one warning naming both paths and use the default settings; any other
    # environment raises `Amber::Exceptions::EnvironmentFileMissing`. Raises
    # `Amber::Exceptions::AmberRootNotReadable` when `path` comes from an
    # unusable `AMBER_ROOT`.
    def self.settings : Amber::Environment::Settings
      @@settings ||= load_settings(env.to_s)
    end

    # Returns true once `settings` has been loaded. Sections registered after
    # this point are missing from the loaded settings.
    def self.settings_loaded? : Bool
      !@@settings.nil?
    end

    # Switches to *env* and loads its settings, with the same rule for a
    # missing environment file as the first `settings` lookup. When loading
    # raises, the environment and the settings stay as they were.
    def self.env=(env : EnvType) : Amber::Environment::Settings
      environment_name = env.to_s.downcase
      loaded_settings = load_settings(environment_name)
      @@env = Env.new(environment_name)
      @@settings = loaded_settings
    end

    # The current environment, read from `AMBER_ENV` on first use
    # (`development` when it is unset).
    def self.env : Amber::Environment::Env
      @@env ||= Env.new
    end

    # Loads the settings for *environment_name*. When both of its environment
    # files are missing, `development` and `test` log one warning naming both
    # paths and use the default settings; every other environment raises
    # `Amber::Exceptions::EnvironmentFileMissing`.
    private def self.load_settings(environment_name : String) : Amber::Environment::Settings
      Loader.new(environment_name, path).settings
    rescue missing : Amber::Exceptions::Environment
      unless Amber::Environment::LIST_OF_FALLBACK_ENVIRONMENTS.includes?(environment_name)
        raise Amber::Exceptions::EnvironmentFileMissing.new(environment_name, missing.yml_path, missing.enc_path)
      end

      ::Log.for(Amber::Environment).warn do
        "Environment file missing for #{environment_name} at #{missing.yml_path} or #{missing.enc_path}. Using default settings."
      end
      default_settings = Settings.from_yaml("default: settings")
      Amber::Configuration::EnvOverride.fill_secret_key_base(default_settings)
      default_settings
    end
  end
end
