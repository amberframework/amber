module Amber::Mailer
  # The base of every error the mailer raises, so an application can rescue
  # mailer failures as one family.
  class Error < Exception
  end

  # Raised when an email cannot be written as a well-formed message: an
  # address is not exactly one mailbox, or a header name or value, or an
  # attachment's file name or media type, holds a character that would end
  # the header line it is written on, or text is not valid UTF-8.
  class InvalidEmailError < Error
  end
end
