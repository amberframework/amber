# A small app with one channel. The flag chooses the hook the channel gets;
# channel_hook_types_spec.cr type-checks it once per flag.
require "../../../../src/amber"

struct HookSocket < Amber::WebSockets::ClientSocket
  channel "room:*", HookChannel

  def on_connect : Bool
    true
  end
end

abstract class HookBaseChannel < Amber::WebSockets::Channel
  {% if flag?(:joined_in_a_parent) %}
    def handle_joined(client_socket, message : String) : Nil
    end
  {% end %}
end

class HookChannel < HookBaseChannel
  {% if flag?(:message_takes_a_string) %}
    def handle_message(client_socket, msg : String) : Nil
    end
  {% elsif flag?(:message_takes_one_socket_class) %}
    def handle_message(client_socket : HookSocket, msg) : Nil
    end
  {% elsif flag?(:message_without_nil) %}
    def handle_message(client_socket, msg)
    end
  {% else %}
    def handle_message(client_socket, msg) : Nil
    end
  {% end %}

  {% if flag?(:joined_takes_a_string) %}
    def handle_joined(client_socket, message : String) : Nil
    end
  {% elsif flag?(:joined_takes_one_socket_class) %}
    def handle_joined(client_socket : HookSocket, message) : Nil
    end
  {% elsif flag?(:joined_takes_one_parameter) %}
    def handle_joined(client_socket) : Nil
    end
  {% elsif flag?(:joined_needs_a_third_parameter) %}
    def handle_joined(client_socket, message, topic) : Nil
    end
  {% end %}
end

Amber::Server.configure { }
Amber::Server.router.draw :web { websocket "/hooks", HookSocket }
