# Keeps the messages logged under one source pattern while a block runs,
# read from the spec's fiber while other fibers write them.
class CapturedLogMessages < Log::Backend
  @lock = Mutex.new
  @list_of_messages = [] of String

  def initialize
    super(:direct)
  end

  # Captures what *source* logs at *level* and above while the block runs.
  def self.capture(source : String, level : Log::Severity, & : CapturedLogMessages ->) : Nil
    messages = new
    Log.builder.bind(source, level, messages)
    begin
      yield messages
    ensure
      Log.builder.unbind(source, level, messages)
    end
  end

  def write(entry : Log::Entry) : Nil
    @lock.synchronize { @list_of_messages << entry.message }
  end

  # Returns `true` once *message* has been logged, waiting at most *wait*.
  def logged_within?(message : String, wait : Time::Span) : Bool
    deadline = Time.instant + wait
    until @lock.synchronize { @list_of_messages.includes?(message) }
      return false if Time.instant >= deadline
      sleep 10.milliseconds
    end
    true
  end
end
