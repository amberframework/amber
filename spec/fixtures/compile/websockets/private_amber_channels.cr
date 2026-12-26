# Two channels in a file where `Amber` without a leading `::` is not the
# framework. channel_hook_types_spec.cr runs both, and channel_hook_types.cr
# type-checks them with a flag that writes the hook's type without the `::`.

# Private to this file, so no other file can see it.
private module Amber
  module WebSockets
    class Message
    end
  end
end

abstract class JoinsBesideAnotherAmber < ::Amber::WebSockets::Channel
  getter list_of_joins = [] of String

  def handle_message(client_socket, msg) : Nil
  end
end

class PrivateAmberChannel < JoinsBesideAnotherAmber
  {% if flag?(:joined_takes_the_files_private_amber) %}
    def handle_joined(client_socket, message : Amber::WebSockets::Message) : Nil
    end
  {% else %}
    def handle_joined(client_socket : ::Amber::WebSockets::ClientSocket, message : ::Amber::WebSockets::Message) : Nil
      list_of_joins << message.topic
    end
  {% end %}
end

# Private as well; channel_hook_types.cr has a public `Depot` without an `Amber`.
private module Depot
  module Amber
    module WebSockets
      class Message
      end
    end
  end

  class Channel < JoinsBesideAnotherAmber
    {% if flag?(:joined_takes_the_amber_of_a_private_namesake) %}
      def handle_joined(client_socket, message : Amber::WebSockets::Message) : Nil
      end
    {% else %}
      def handle_joined(client_socket : ::Amber::WebSockets::ClientSocket, message : ::Amber::WebSockets::Message) : Nil
        list_of_joins << message.topic
      end
    {% end %}
  end
end

# The name by which another file reaches the private channel.
alias PrivateNamespaceChannel = Depot::Channel
