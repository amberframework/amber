module Amber::WebSockets
  # Owns the bounded set of channel classes and paths declared by the app.
  # Its lifetime is the listener owner's, including across adapter switches.
  # :nodoc:
  module ChannelBindings
    # Shared by the installed callback and its owning adapter. A backend
    # can raise before or after deleting a callback. Either way, only the
    # next successful registration can deliver after the removal attempt.
    class Registration
      Log = ::Log.for(self)
      @active = Atomic(Bool).new(false)
      @rollback : Proc(Nil)?
      @retired = false
      @requires_atomic_install = false

      # Supplies selective cleanup while backend subscription is pending.
      def on_rollback(&@rollback : -> Nil) : Nil
      end

      # An adapter supporting only topic-wide cleanup must complete its
      # atomic subscription before that path can be removed.
      # collar: none, PubSubAdapter calls this before subscribe (reliability_spec.cr)
      def require_atomic_installation(path : String) : Nil
        raise IO::Error.new("WebSocket listener installation retired for #{path}") if @retired
        @requires_atomic_install = true
      end

      # Refuses reentrant removal before any backend or registry mutation.
      # collar: none, both adapter removal wrappers call this under the lock (reliability_spec.cr)
      def check_removal(path : String) : Nil
        if @requires_atomic_install && !active? && @rollback.nil?
          raise IO::Error.new("Cannot remove #{path} during atomic WebSocket listener installation")
        end
      end

      # Detaches the pending cleanup on success. If installation failed
      # or lost ownership, discard only this attempt's physical callback.
      # collar: none, register_channel_once releases pending installs in ensure (reliability_spec.cr)
      def finish_installation(adapter : String, path : String) : Nil
        undo = @rollback
        @rollback = nil
        invoke_rollback(undo) if undo && !active?
      rescue error : RollbackFailed
        Log.error(exception: error.cause || error) { "WebSocket listener rollback failed for #{adapter} on #{path}" }
      end

      private class RollbackFailed < Exception
      end

      # Only the application's compensating callback belongs to this boundary.
      # collar: none, finish_installation reports a secondary error separately (reliability_spec.cr)
      private def invoke_rollback(undo : Proc(Nil)) : Nil
        undo.call
      rescue error : Exception
        raise RollbackFailed.new("Adapter rollback failed", cause: error)
      end

      # Reports whether installation completed and the binding is still live.
      def active? : Bool
        @active.get
      end

      # Transitions under the owning adapter's registration lock.
      # collar: none, register_channel_once and removal wrappers own activation and retirement (reliability_spec.cr)
      def active=(value : Bool) : Bool
        @retired = true unless value
        @active.set(value)
      end
    end

    @channel_bindings = Hash(Tuple(Channel.class, String), Registration).new
    # A custom unsubscribe_all can delegate to unsubscribe for each path.
    @binding_lock = Mutex.new(:reentrant)

    # Reserve before calling the backend. Other fibers wait on the lock.
    # A recursive install on the owning fiber must fail before subscribing.
    # collar: none, internal adapter entry called by Channel#adapter and tested directly in channel_bindings_spec.cr
    def register_channel_once(binding : Channel.class, path : String, & : Registration ->) : Nil
      key = {binding, path}
      @binding_lock.synchronize do
        if existing = @channel_bindings[key]?
          return if existing.active?
          raise IO::Error.new("WebSocket listener installation already in progress for #{path}")
        end
        registration = Registration.new
        @channel_bindings[key] = registration
        begin
          yield registration
          current = @channel_bindings[key]?
          unless registration.same?(current)
            raise IO::Error.new("WebSocket listener installation retired for #{path}")
          end
          registration.active = true
        ensure
          if !registration.active? && registration.same?(@channel_bindings[key]?)
            @channel_bindings.delete(key)
          end
          registration.finish_installation(self.class.name, path)
        end
      end
    end

    # Removal and installation acquire the binding lock before the
    # adapter's subscriber lock. Preserve other paths on a single removal.
    # collar: none, the generated unsubscribe wrapper is exercised before and after backend removal in reliability_spec.cr
    protected def remove_channel_listeners(path : String, & : ->) : Nil
      @binding_lock.synchronize do
        @channel_bindings.each do |key, registration|
          registration.check_removal(path) if key[1] == path
        end
        begin
          yield
        ensure
          @channel_bindings.reject! do |key, registration|
            matches = key[1] == path
            registration.active = false if matches
            matches
          end
        end
      end
    end

    # Retires every callback even when the adapter removed only some of them.
    # collar: none, the generated unsubscribe_all wrapper is exercised on both failure paths in reliability_spec.cr
    protected def remove_all_channel_listeners(& : ->) : Nil
      @binding_lock.synchronize do
        @channel_bindings.each { |key, registration| registration.check_removal(key[1]) }
        begin
          yield
        ensure
          @channel_bindings.each_value(&.active=(false))
          @channel_bindings.clear
        end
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
      {% topic_removals = adapter.methods.select { |method| method.name == "unsubscribe" && !method.abstract? } %}
      {% all_removals = adapter.methods.select { |method| method.name == "unsubscribe_all" && !method.abstract? } %}
      # A shape the wrapper cannot repeat exactly would skip the retirement
      # or break previous_def, so it stops the build with the supported shape.
      {% for removal in topic_removals %}
        {% if removal.args.size != 1 || removal.splat_index || removal.double_splat || removal.block_arg || removal.accepts_block? || !removal.free_vars.empty? %}
          {% removal.raise "Amber::Adapters::PubSubAdapter: #{adapter}#unsubscribe must take exactly one positional parameter (no splat, double splat, extra parameter, block or forall) so Amber can retire channel registrations when it runs" %}
        {% end %}
      {% end %}
      {% for removal in all_removals %}
        {% if !removal.args.empty? || removal.double_splat || removal.block_arg || removal.accepts_block? %}
          {% removal.raise "Amber::Adapters::PubSubAdapter: #{adapter}#unsubscribe_all must take no parameters (no splat, double splat, block or defaulted parameter) so Amber can retire channel registrations when it runs" %}
        {% end %}
      {% end %}
      # previous_def cannot reach a removal method an included module
      # provides. Walking the ancestors in lookup order, each module removal
      # method needs a method with the same parameter restrictions in the
      # adapter or in a class before that module; otherwise the build stops.
      {% for removal_name in ["unsubscribe", "unsubscribe_all"] %}
        {% list_of_wrapped_signatures = adapter.methods.select { |method| method.name == removal_name && !method.abstract? }.map { |method| method.args.map(&.restriction).stringify } %}
        {% for ancestor in adapter.ancestors %}
          {% for method in ancestor.methods.select { |candidate| candidate.name == removal_name && !candidate.abstract? } %}
            {% signature = method.args.map(&.restriction).stringify %}
            {% if !ancestor.module? %}
              {% list_of_wrapped_signatures << signature %}
            {% elsif !list_of_wrapped_signatures.includes?(signature) %}
              {% method.raise "Amber::Adapters::PubSubAdapter: #{adapter}##{removal_name.id} comes from the included module #{ancestor}; define #{removal_name.id} with the same parameters in #{adapter} itself (it may call super) so Amber can retire channel registrations when it runs" %}
            {% end %}
          {% end %}
        {% end %}
      {% end %}
      {% removes_all = !all_removals.empty? %}
      {% if !topic_removals.empty? || removes_all %}
        # Keeps the adapter's original removal operation and invalidates
        # matching channel registrations in the same critical section.
        class ::{{ adapter }}
          {% for removal in topic_removals %}
            {% parameter = removal.args.first %}
            # Removes the listeners and registration keys for one path. The
            # parameter repeats the original's name, restriction and default
            # so previous_def resolves to that exact overload.
            def unsubscribe({{ parameter }}) : Nil
              %path = {{ parameter.internal_name }}
              if %path.is_a?(String)
                remove_channel_listeners(%path) { previous_def({{ parameter.internal_name }}) }
              else
                previous_def({{ parameter.internal_name }})
              end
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
  def install_channel_listener(path : String, registration : Amber::WebSockets::ChannelBindings::Registration, &listener : String, JSON::Any -> Nil) : Nil
    registration.require_atomic_installation(path)
    subscribe(path, &listener)
  end
end

# Gives the legacy adapter the same registration lifetime.
class Amber::WebSockets::Adapters::MemoryAdapter
  include Amber::WebSockets::ChannelBindings
end
