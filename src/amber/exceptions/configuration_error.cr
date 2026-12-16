module Amber::Exceptions
  class ConfigurationError < Exception
    getter list_of_errors : Array(String)

    def initialize(message : String)
      @list_of_errors = [message]
      super(message)
    end

    def initialize(@list_of_errors : Array(String))
      super("Configuration errors:\n" + @list_of_errors.map { |e| "  - #{e}" }.join("\n"))
    end

    # Raises the refusals a `validate!` collected, so one pass reports every
    # bad setting. Nothing is raised when *list_of_refusals* is empty. A single
    # refusal is raised as it is, keeping its own message. Two or more are
    # raised as one error listing every message, in the order collected.
    def self.raise_collected(list_of_refusals : Array(ConfigurationError)) : Nil
      return if list_of_refusals.empty?
      raise list_of_refusals.first if list_of_refusals.size == 1
      raise new(list_of_refusals.flat_map(&.list_of_errors))
    end

    # Runs the block and adds the `ConfigurationError` it raises, if any, to
    # *list_of_refusals*, so a check that raises can sit among checks that
    # collect.
    def self.collect(list_of_refusals : Array(ConfigurationError), & : -> _) : Nil
      yield
    rescue refusal : ConfigurationError
      list_of_refusals << refusal
    end
  end
end

module Amber::Exceptions
  # Raised by the first `Amber.settings` lookup, and by `Amber.env=`, when
  # both environment files are missing in an environment other than
  # `development` and `test`: such a process does not start on the default
  # settings.
  class EnvironmentFileMissing < ConfigurationError
    getter environment : String
    getter yml_path : String
    getter enc_path : String

    # Builds the refusal for *environment*, naming both absolute paths the
    # loader looked for.
    def initialize(@environment : String, @yml_path : String, @enc_path : String)
      super(
        "Environment file missing for #{@environment}: Amber looked for #{@yml_path} and #{@enc_path}. " \
        "Outside development and test Amber does not start on default settings; " \
        "add one of these files, or set AMBER_ROOT to the application's root directory."
      )
    end
  end

  # Raised when the `AMBER_ROOT` environment variable is set but does not
  # name a directory the process can enter and read, so the configuration directory cannot be
  # found from it.
  class AmberRootNotReadable < ConfigurationError
    getter amber_root : String

    # Builds the refusal for the value *amber_root* that `AMBER_ROOT` held.
    def initialize(@amber_root : String)
      super(
        "AMBER_ROOT is #{@amber_root.inspect}, which is not a directory this process can enter and read. " \
        "Set AMBER_ROOT to the application's root directory (the one that holds config/environments), " \
        "or unset it to look in the working directory."
      )
    end
  end
end
