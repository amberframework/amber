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
