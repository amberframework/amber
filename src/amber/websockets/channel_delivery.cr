module Amber::WebSockets
  # Identifies a decoded channel message by its sending socket and the
  # concrete topic the socket joined. Its application fields stay opaque
  # until the adapter passes them to the application's callback.
  # :nodoc:
  struct ChannelDelivery
    # Returns the socket that sent this message.
    getter sender : ClientSocket

    # Returns the exact joined topic, including the room identifier.
    getter topic : String

    # Captures routing information at the decoder boundary.
    def initialize(@sender : ClientSocket, @topic : String)
    end
  end
end
