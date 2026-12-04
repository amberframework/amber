module Amber::Mica::HTTP2
  # Which end of the connection a `Connection` is. A client opens streams
  # with odd identifiers and sends the connection preface; a server answers
  # them.
  enum Role
    Server
    Client
  end

  # The stream states of RFC 9113, section 5.1. The reserved states belong
  # to server push, which Mica turns off (we advertise
  # SETTINGS_ENABLE_PUSH 0 and never promise), so a stream is never in them.
  enum StreamState
    Idle
    ReservedLocal
    ReservedRemote
    Open
    HalfClosedLocal
    HalfClosedRemote
    Closed
  end
end
