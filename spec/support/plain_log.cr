require "../spec_helper"
require "log/spec"

# Sends requests whose specs use `Log.capture` or a backend to check exact log text.
module PlainLog
  # Runs *request* through *pipe* with plain Amber log output. Switching
  # environments replaces the settings, so it scopes the change to the
  # current logging object and leaves process color alone.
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
