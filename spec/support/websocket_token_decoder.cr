require "json"
require "../../src/amber/websockets/decoders/json_decoder"

module Amber::WebSockets
  # Maps a custom wire token to an application-defined event payload.
  class TokenDecoder < Decoders::JsonDecoder
    # Decodes ordinary joins as JSON and the application token as a message.
    def decode(raw : String) : JSON::Any
      raise Decoders::DecoderError.new("invalid token") if raw == "invalid-token"
      return super("[]") if raw == "array-token"
      if raw == "join-token"
        return super(%({"event":"join","topic":"ws_retry:1","payload":[null,{"custom":true}],"ref":"join-ref"}))
      end
      return super unless raw == "deliver-token"
      super(%({"event":"message","topic":"ws_retry:1","payload":[null,{"custom":true}],"ref":"token"}))
    end
  end
end
