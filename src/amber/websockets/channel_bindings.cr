module Amber::WebSockets
  # Owns the bounded set of channel classes and paths declared by the app.
  # Its lifetime is the listener owner's, including across adapter switches.
  # :nodoc:
  module ChannelBindings
    @channel_bindings = Set(Tuple(Channel.class, String)).new
    # A custom unsubscribe_all can delegate to unsubscribe for each path.
    @binding_lock = Mutex.new(:reentrant)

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

    # Removal and installation acquire the binding lock before the
    # adapter's subscriber lock. Preserve other paths on a single removal.
    protected def remove_channel_listeners(path : String, & : ->) : Nil
      @binding_lock.synchronize do
        yield
        @channel_bindings.reject! { |key| key[1] == path }
      end
    end

    # Clears registrations only after the adapter has dropped its listeners.
    protected def remove_all_channel_listeners(& : ->) : Nil
      @binding_lock.synchronize do
        yield
        @channel_bindings.clear
      end
    end
  end
end

# Stores WebSocket registrations on the configured adapter instance.
abstract class Amber::Adapters::PubSubAdapter
  include Amber::WebSockets::ChannelBindings

  # Preserve the existing abstract interface. Intercept each implementation
  # once, including adapters compiled in application code. Inherited methods
  # use their defining class's wrapper. As with Amber::Contract, previous_def
  # invokes the original body with its regular receiver and arguments.
  macro finished
    {% for adapter in @type.all_subclasses %}
      {% removes_topic = adapter.methods.any? { |method| method.name == "unsubscribe" && method.args.size == 1 && !method.abstract? } %}
      {% removes_all = adapter.methods.any? { |method| method.name == "unsubscribe_all" && method.args.empty? && !method.abstract? } %}
      {% if removes_topic || removes_all %}
        # Keeps the adapter's original removal operation and invalidates
        # matching channel registrations in the same critical section.
        class ::{{ adapter }}
          {% if removes_topic %}
            # Removes the listeners and registration keys for one path.
            def unsubscribe(topic : String) : Nil
              remove_channel_listeners(topic) { previous_def(topic) }
            end
          {% end %}
          {% if removes_all %}
            # Removes all listeners and registration keys together.
            def unsubscribe_all : Nil
              remove_all_channel_listeners { previous_def }
            end
          {% end %}
        end
      {% end %}
    {% end %}
  end

  # Installs one application channel callback. Custom adapters must make
  # subscribe atomic or undo a partial installation before raising.
  # :nodoc:
  def install_channel_listener(path : String, &listener : String, JSON::Any -> Nil) : Nil
    subscribe(path, &listener)
  end
end

# Gives the legacy adapter the same registration lifetime.
class Amber::WebSockets::Adapters::MemoryAdapter
  include Amber::WebSockets::ChannelBindings
end
