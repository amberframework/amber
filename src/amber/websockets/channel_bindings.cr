module Amber::WebSockets
  # Owns the bounded set of channel classes and paths declared by the app.
  # Its lifetime is the listener owner's, including across adapter switches.
  # :nodoc:
  module ChannelBindings
    @channel_bindings = Set(Tuple(Channel.class, String)).new
    @binding_lock = Mutex.new

    # Commits a binding only after its listener is installed. A failed
    # subscription leaves the same binding available for the next dispatch.
    # collar: none, internal adapter entry called by Channel#adapter and tested directly in channel_bindings_spec.cr
    def register_channel_once(binding : Channel.class, path : String, & : ->) : Nil
      key = {binding, path}
      @binding_lock.synchronize do
        unless @channel_bindings.includes?(key)
          yield
          @channel_bindings << key
        end
      end
    end
  end
end

# Stores WebSocket registrations on the configured adapter instance.
abstract class Amber::Adapters::PubSubAdapter
  include Amber::WebSockets::ChannelBindings
end

# Gives the legacy adapter the same registration lifetime.
class Amber::WebSockets::Adapters::MemoryAdapter
  include Amber::WebSockets::ChannelBindings
end
