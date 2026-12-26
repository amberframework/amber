# The payload the user room's clients send: `{"message":"..."}`.
struct WebSocketsFixtureChat
  include JSON::Serializable

  getter message : String
end

struct UserSocket < Amber::WebSockets::ClientSocket
  property test_field = Array(String).new
  property list_of_errors = Array(Exception).new

  channel "user_room:*", UserChannel

  # The specs' sockets are built from requests with no session; they all
  # belong to one owner, so a spec can recover what it disconnected.
  def recovery_identity : String?
    "spec-user"
  end

  def on_disconnect(**args)
    test_field.push("on close #{self.id}")
  end

  def on_reconnect
    test_field.push("reconnected #{self.connection_id}")
  end

  def on_error(ex : Exception)
    list_of_errors.push(ex)
  end

  def handle_error(ex : Exception, context : String = "unknown")
    list_of_errors.push(ex)
  end
end

# A socket type that uses the text decoder
struct TextDecoderSocket < Amber::WebSockets::ClientSocket
  channel "text_room:*", TextChannel

  def self.decoder : Amber::WebSockets::Decoders::Decoder
    Amber::WebSockets::Decoders::TextDecoder.new
  end
end

# A socket whose `on_disconnect` yields for a while, as one that writes to a
# database does, so a spec can send it a message during the cleanup.
struct SlowDisconnectSocket < Amber::WebSockets::ClientSocket
  property list_of_disconnects = Array(String).new

  # Built from a request with no session; it names an owner so its
  # disconnect leaves a reconnection entry.
  def recovery_identity : String?
    "spec-user"
  end

  channel "slow_room:*", SlowRoomChannel

  def on_disconnect
    sleep 100.milliseconds
    list_of_disconnects.push(id)
  end
end

class SlowRoomChannel < Amber::WebSockets::Channel
  def handle_message(client_socket, msg) : Nil; end
end

# A socket whose channel's `handle_joined` yields for a while, as one that
# checks room membership in a database does, so a spec can disconnect it
# while a join is still in progress.
struct SlowJoinSocket < Amber::WebSockets::ClientSocket
  property list_of_disconnects = Array(String).new
  property list_of_started_joins = Array(String).new
  property list_of_finished_joins = Array(String).new

  channel "gate_room:*", GateRoomChannel

  def on_disconnect
    list_of_disconnects.push(id)
  end
end

class GateRoomChannel < Amber::WebSockets::Channel
  def handle_joined(client_socket, msg) : Nil
    if client_socket.responds_to?(:list_of_started_joins)
      client_socket.list_of_started_joins.push(client_socket.id)
    end
    sleep 100.milliseconds
  end

  def after_join(client_socket)
    if client_socket.responds_to?(:list_of_finished_joins)
      client_socket.list_of_finished_joins.push(client_socket.id)
    end
  end

  def handle_message(client_socket, msg) : Nil; end
end

# Counts every disconnect cleanup attempt, including the ones the run-once
# latch turns away, so a spec can wait until both disconnect paths have
# fired. It is declared inside `Amber::WebSockets` so its override can stay
# protected, as the library's method is, and still be called by `Server`.
module Amber::WebSockets
  struct CleanupCountingSocket < ClientSocket
    property list_of_disconnects = Array(String).new
    property list_of_cleanup_attempts = Array(String).new

    def on_disconnect
      list_of_disconnects.push(id)
    end

    protected def clean_up_after_disconnect : Nil
      list_of_cleanup_attempts.push(id)
      super
    end
  end
end

class UserChannel < Amber::WebSockets::Channel
  property test_field = Array(String).new
  property list_of_errors = Array(Exception).new

  def handle_leave(client_socket)
    test_field.push("handle leave #{client_socket.id}")
  end

  def handle_joined(client_socket, msg) : Nil
    test_field.push("handle joined #{client_socket.id}")
  end

  def after_join(client_socket)
    test_field.push("after join #{client_socket.id}")
  end

  def after_leave(client_socket)
    test_field.push("after leave #{client_socket.id}")
  end

  def on_error(ex : Exception, client_socket)
    list_of_errors.push(ex)
  end

  def handle_message(client_socket, msg) : Nil
    test_field.push(msg.payload_as(WebSocketsFixtureChat).message)
  end
end

class TextChannel < Amber::WebSockets::Channel
  property test_field = Array(String).new

  def handle_joined(client_socket, msg) : Nil
    test_field.push("handle joined #{client_socket.id}")
  end

  def handle_leave(client_socket)
    test_field.push("handle leave #{client_socket.id}")
  end

  def handle_message(client_socket, msg) : Nil
    test_field.push(msg.payload_as(String?) || "no payload")
  end
end

# A channel that raises errors to test error isolation
class ErrorChannel < Amber::WebSockets::Channel
  property test_field = Array(String).new
  property list_of_errors = Array(Exception).new

  def handle_joined(client_socket, msg) : Nil
    raise "join error"
  end

  def handle_message(client_socket, msg) : Nil
    raise "message error"
  end

  def on_error(ex : Exception, client_socket)
    list_of_errors.push(ex)
  end
end

# Records each text message `on_text_bytes` receives, so a spec can tell
# whether `Server.create_endpoint` handed the socket a `Connection`.
struct BytesReadingSocket < Amber::WebSockets::ClientSocket
  property list_of_text_byte_messages = Array(String).new

  def on_text_bytes(payload : Bytes) : Nil
    list_of_text_byte_messages << String.new(payload)
  end
end

# Records each message `on_message` receives, so a spec can check what the
# default `on_text_bytes` passes on. Declared inside `Amber::WebSockets`, as
# `CleanupCountingSocket` is, so its protected override can still be called
# from the specs that call `on_message` on any registered socket.
module Amber::WebSockets
  struct MessageRecordingSocket < ClientSocket
    property list_of_messages = Array(String).new

    protected def on_message(message)
      list_of_messages << message
    end
  end
end

# A socket whose channel sends each message it receives back to the room, as
# the `Channel` doc comment shows, so a spec can follow a message from one
# client to the others through a real channel.
struct ChatRoomSocket < Amber::WebSockets::ClientSocket
  channel "chat_room:*", ChatRoomChannel
end

class ChatRoomChannel < Amber::WebSockets::Channel
  def handle_message(client_socket, msg) : Nil
    rebroadcast!(msg)
  end
end

# Relays what it receives with each of the calls a channel can use, named by
# the message's `subject`.
class RelayRoomChannel < Amber::WebSockets::Channel
  def handle_message(client_socket, msg) : Nil
    case msg.json_unmapped["subject"].as_s
    when "message"           then rebroadcast!(msg)
    when "payload"           then rebroadcast!(msg.payload)
    when "payload_to_topic"  then rebroadcast!(msg.payload, msg.topic)
    when "broadcast_payload" then broadcast!(msg.payload, msg.topic)
    when "message_to_topic"  then rebroadcast!(msg, "relay_room:archive")
    when "payload_as_h"      then rebroadcast!(msg.payload.as_h)
    end
  end
end

struct RelayRoomSocket < Amber::WebSockets::ClientSocket
  channel "relay_room:*", RelayRoomChannel
  channel "chat_room:*", ChatRoomChannel
end
