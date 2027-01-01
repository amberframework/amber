# Sends requests whose specs compare the exact text of Amber's log messages.
module PlainLog
  # Runs *request* through *pipe* with plain Amber log output. Use the
  # current environment's logging settings and leave process color alone.
  def self.request(pipe : Amber::Pipe::Base, request : HTTP::Request) : HTTP::Client::Response
    logging = Amber.settings.logging
    previous = logging.colorize
    begin
      logging.colorize = false
      create_request_and_return_io(pipe, request)
    ensure
      logging.colorize = previous
    end
  end
end
