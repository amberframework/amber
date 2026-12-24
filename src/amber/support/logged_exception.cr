require "./control_characters"

module Amber::Support
  # :nodoc:
  #
  # Stands in for an exception in the log when its message, or that of one of
  # its causes, holds a control character. Such a message can quote a request,
  # and a line break or an escape sequence in it would forge log lines. This
  # one prints like the original with those characters written as escapes.
  class LoggedException < Exception
    # The exception that was raised.
    getter original : Exception

    # Returns *exception* itself when nothing in it needs an escape, so a log
    # backend sees the class that was raised, and a stand-in otherwise.
    def self.for(exception : Exception) : Exception
      needs_escapes?(exception) ? new(exception) : exception
    end

    def initialize(@original : Exception)
      message = @original.message
      cause = @original.cause
      super(message ? ControlCharacters.escape(message) : nil, cause ? LoggedException.for(cause) : nil)
      @callstack = @original.callstack
    end

    # Prints as `Exception` does, with the class of the original.
    def inspect_with_backtrace(io : IO) : Nil
      io << message << " (" << @original.class << ")\n"
      backtrace?.try &.each { |frame| io << "  from " << frame << '\n' }
      if cause = @cause
        io << "Caused by: "
        cause.inspect_with_backtrace(io)
      end
      io.flush
    end

    private def self.needs_escapes?(exception : Exception) : Bool
      error = exception.as(Exception?)
      while error
        message = error.message
        return true if message && !ControlCharacters.escape(message).same?(message)
        error = error.cause
      end
      false
    end
  end
end
