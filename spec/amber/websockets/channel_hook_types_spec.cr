require "../../spec_helper"
require "../../fixtures/compile/websockets/private_amber_channels"

# Type-checks channel_hook_types.cr with *flag*, which chooses the hook the
# app's channel gets, in a child process.
private def type_check_channel_hook(flag : String) : {Bool, String}
  fixture = File.expand_path("../../fixtures/compile/websockets/channel_hook_types.cr", __DIR__)
  output = IO::Memory.new
  status = Process.run(FixtureCompiler.executable, ["build", "--no-codegen", "--no-color", "-D#{flag}", fixture], output: output, error: output)
  {status.success?, output.to_s}
end

private abstract class CountingJoinChannel < Amber::WebSockets::Channel
  getter list_of_joins = [] of String

  def handle_message(client_socket, msg) : Nil
  end
end

private class UntypedJoinChannel < CountingJoinChannel
  def handle_joined(client_socket, message) : Nil
    list_of_joins << message.topic
  end
end

private class TypedJoinChannel < CountingJoinChannel
  def handle_joined(client_socket : ::Amber::WebSockets::ClientSocket, message : ::Amber::WebSockets::Message) : Nil
    list_of_joins << message.topic
  end
end

private class WiderJoinChannel < CountingJoinChannel
  def handle_joined(client_socket : ::Amber::WebSockets::ClientSocket?, message : ::Amber::WebSockets::Message | String, reason : String = "none") : Nil
    list_of_joins << (message.is_a?(String) ? message : message.topic)
  end
end

private class SplatJoinChannel < CountingJoinChannel
  def handle_joined(*arguments) : Nil
    list_of_joins << arguments[1].topic
  end
end

private class SplatAfterJoinChannel < CountingJoinChannel
  def handle_joined(client_socket : ::Amber::WebSockets::ClientSocket, *messages, strict : Bool = false) : Nil
    list_of_joins << messages[0].topic
  end
end

private class SplatPastJoinChannel < CountingJoinChannel
  def handle_joined(client_socket, message, *rest) : Nil
    list_of_joins << message.topic
  end
end

private module JoinCheck
  def handle_joined(client_socket, message) : Nil
    list_of_joins << message.topic
  end
end

private class IncludedJoinChannel < CountingJoinChannel
  include JoinCheck
end

private class SuperJoinChannel < CountingJoinChannel
  def handle_joined(client_socket, message) : Nil
    super
    list_of_joins << message.topic
  end
end

private class OverloadedJoinChannel < CountingJoinChannel
  def handle_joined(client_socket, message : String) : Nil
    list_of_joins << "text"
  end

  def handle_joined(client_socket, message : ::Amber::WebSockets::Message) : Nil
    list_of_joins << message.topic
  end
end

private class InheritedJoinChannel < TypedJoinChannel
end

private class GenericJoinChannel(T) < CountingJoinChannel
  def handle_joined(client_socket, message) : Nil
    list_of_joins << message.topic
  end
end

private class TypedGenericJoinChannel(T) < CountingJoinChannel
  def handle_joined(client_socket : ::Amber::WebSockets::ClientSocket, message : ::Amber::WebSockets::Message) : Nil
    list_of_joins << message.topic
  end
end

private class GenericParentJoinChannel < GenericJoinChannel(String)
end

private module GenericJoinCheck(T)
  def handle_joined(client_socket, message) : Nil
    list_of_joins << message.topic
  end
end

private class GenericModuleJoinChannel < CountingJoinChannel
  include GenericJoinCheck(Int32)
end

private class EnumerableJoinChannel < CountingJoinChannel
  include Enumerable(Int32)

  def each(& : Int32 ->) : Nil
    yield 1
  end

  def handle_joined(client_socket, message) : Nil
    list_of_joins << message.topic
  end
end

private module RoomStore(T)
  getter list_of_rooms = [] of T
end

private class RoomStoreJoinChannel < CountingJoinChannel
  include RoomStore(String)

  def handle_joined(client_socket, message) : Nil
    list_of_joins << message.topic
  end
end

private class NilableJoinChannel < CountingJoinChannel
  def handle_joined(client_socket : ::Amber::WebSockets::ClientSocket, message : (::Amber::WebSockets::Message | String)?) : Nil
    list_of_joins << message.topic if message.is_a?(::Amber::WebSockets::Message)
  end
end

private class NestedLastJoinChannel < CountingJoinChannel
  def handle_joined(client_socket : ::Amber::WebSockets::ClientSocket, message : String | (Int32 | ::Amber::WebSockets::Message)) : Nil
    list_of_joins << message.topic if message.is_a?(::Amber::WebSockets::Message)
  end
end

private class UnionJoinChannel < CountingJoinChannel
  def handle_joined(client_socket : ::Amber::WebSockets::ClientSocket, message : ::Union(::Amber::WebSockets::Message, String)) : Nil
    list_of_joins << message.topic if message.is_a?(::Amber::WebSockets::Message)
  end
end

private class NilableUnionJoinChannel < CountingJoinChannel
  def handle_joined(client_socket : ::Amber::WebSockets::ClientSocket, message : ::Union(::Amber::WebSockets::Message, String)?) : Nil
    list_of_joins << message.topic if message.is_a?(::Amber::WebSockets::Message)
  end
end

private class NestedSocketJoinChannel < CountingJoinChannel
  def handle_joined(client_socket : (::Amber::WebSockets::ClientSocket | String)?, message) : Nil
    list_of_joins << message.topic
  end
end

# Each channel below gives a parent that already handles messages a hook of its
# own, so a hook that Amber passes over shows as "parent".
private class CountingMessageChannel < Amber::WebSockets::Channel
  getter list_of_messages = [] of String

  def handle_message(client_socket, msg) : Nil
    list_of_messages << "parent"
  end
end

private class UntypedMessageChannel < CountingMessageChannel
  def handle_message(client_socket, msg) : Nil
    list_of_messages << msg.topic
  end
end

private class TypedMessageChannel < CountingMessageChannel
  def handle_message(client_socket : ::Amber::WebSockets::ClientSocket, msg : ::Amber::WebSockets::Message) : Nil
    list_of_messages << msg.topic
  end
end

private class WiderMessageChannel < CountingMessageChannel
  def handle_message(client_socket : ::Amber::WebSockets::ClientSocket?, msg : ::Amber::WebSockets::Message | String, reason : String = "none") : Nil
    list_of_messages << (msg.is_a?(String) ? msg : msg.topic)
  end
end

private class SplatMessageChannel < CountingMessageChannel
  def handle_message(*arguments) : Nil
    list_of_messages << arguments[1].topic
  end
end

private class OverloadedMessageChannel < CountingMessageChannel
  def handle_message(client_socket, msg : String) : Nil
    list_of_messages << "text"
  end

  def handle_message(client_socket, msg : ::Amber::WebSockets::Message) : Nil
    list_of_messages << msg.topic
  end
end

private class GenericMessageChannel(T) < CountingMessageChannel
  def handle_message(client_socket, msg : ::Amber::WebSockets::Message) : Nil
    list_of_messages << msg.topic
  end
end

private module GenericMessageHook(T)
  def handle_message(client_socket, msg) : Nil
    list_of_messages << msg.topic
  end
end

private class GenericModuleMessageChannel < CountingMessageChannel
  include GenericMessageHook(Int32)
end

private class NilableMessageChannel < CountingMessageChannel
  def handle_message(client_socket : ::Amber::WebSockets::ClientSocket, msg : (::Amber::WebSockets::Message | String)?) : Nil
    list_of_messages << msg.topic if msg.is_a?(::Amber::WebSockets::Message)
  end
end

private class NestedLastMessageChannel < CountingMessageChannel
  def handle_message(client_socket : ::Amber::WebSockets::ClientSocket, msg : String | (Int32 | ::Amber::WebSockets::Message)) : Nil
    list_of_messages << msg.topic if msg.is_a?(::Amber::WebSockets::Message)
  end
end

private class UnionMessageChannel < CountingMessageChannel
  def handle_message(client_socket : ::Amber::WebSockets::ClientSocket, msg : ::Union(::Amber::WebSockets::Message, String)) : Nil
    list_of_messages << msg.topic if msg.is_a?(::Amber::WebSockets::Message)
  end
end

private class NilableUnionMessageChannel < CountingMessageChannel
  def handle_message(client_socket : ::Amber::WebSockets::ClientSocket, msg : ::Union(::Amber::WebSockets::Message, String)?) : Nil
    list_of_messages << msg.topic if msg.is_a?(::Amber::WebSockets::Message)
  end
end

describe Amber::WebSockets::Channel do
  describe "the types of its hooks" do
    join = Amber::WebSockets::Message.new("join", "room:1")

    {
      "untyped parameters"             => UntypedJoinChannel,
      "ClientSocket and Message"       => TypedJoinChannel,
      "wider types and a default"      => WiderJoinChannel,
      "a splat"                        => SplatJoinChannel,
      "a splat for the message"        => SplatAfterJoinChannel,
      "a splat after both"             => SplatPastJoinChannel,
      "an included module's hook"      => IncludedJoinChannel,
      "a call of the default"          => SuperJoinChannel,
      "one overload that takes them"   => OverloadedJoinChannel,
      "a parent's typed handle_joined" => InheritedJoinChannel,
      "a generic channel around it"    => GenericJoinChannel(String),
      "types in a generic channel"     => TypedGenericJoinChannel(String),
      "a generic parent's hook"        => GenericParentJoinChannel,
      "a generic module's hook"        => GenericModuleJoinChannel,
      "Enumerable(Int32) beside it"    => EnumerableJoinChannel,
      "a generic helper beside it"     => RoomStoreJoinChannel,
      "a union in parentheses and ?"   => NilableJoinChannel,
      "a type deep in a union"         => NestedLastJoinChannel,
      "::Union"                        => UnionJoinChannel,
      "::Union in a union"             => NilableUnionJoinChannel,
      "a nested union for the socket"  => NestedSocketJoinChannel,
    }.each do |description, channel_class|
      it "calls a handle_joined with #{description}" do
        _, socket = create_user_socket
        channel = channel_class.new("room:1")
        channel.subscribe_to_channel(socket, join).should be_true
        channel.list_of_joins.should eq ["room:1"]
      end
    end

    {
      "a file with a private Amber"      => PrivateAmberChannel,
      "a private namespace with its own" => PrivateNamespaceChannel,
    }.each do |description, channel_class|
      it "calls a handle_joined typed with a leading :: in #{description}" do
        _, socket = create_user_socket
        channel = channel_class.new("room:1")
        channel.subscribe_to_channel(socket, join).should be_true
        channel.list_of_joins.should eq ["room:1"]
      end
    end

    {
      "untyped parameters"           => UntypedMessageChannel,
      "ClientSocket and Message"     => TypedMessageChannel,
      "wider types and a default"    => WiderMessageChannel,
      "a splat"                      => SplatMessageChannel,
      "one overload that takes them" => OverloadedMessageChannel,
      "types in a generic channel"   => GenericMessageChannel(String),
      "a generic module's hook"      => GenericModuleMessageChannel,
      "a union in parentheses and ?" => NilableMessageChannel,
      "a type deep in a union"       => NestedLastMessageChannel,
      "::Union"                      => UnionMessageChannel,
      "::Union in a union"           => NilableUnionMessageChannel,
    }.each do |description, channel_class|
      it "calls a handle_message with #{description}, not its parent's" do
        _, socket = create_user_socket
        channel = channel_class.new("room:1")
        channel.subscribe_to_channel(socket, join).should be_true
        channel.handle_message(socket, join)
        channel.list_of_messages.should eq ["room:1"]
      end
    end

    context "just past the boundary: a hook that Amber would pass over" do
      {
        "joined_takes_a_string"                              => "HookChannel#handle_joined must accept every (client_socket : ::Amber::WebSockets::ClientSocket, message : ::Amber::WebSockets::Message): leave both untyped or write these names with the leading `::`; a join that it does not take would be accepted without its check",
        "joined_takes_one_socket_class"                      => "HookChannel#handle_joined must accept",
        "joined_takes_the_short_message"                     => "HookChannel#handle_joined must accept",
        "joined_takes_the_short_socket"                      => "HookChannel#handle_joined must accept",
        "joined_takes_one_parameter"                         => "HookChannel#handle_joined must accept",
        "joined_needs_a_third_parameter"                     => "HookChannel#handle_joined must accept",
        "joined_in_a_parent"                                 => "HookBaseChannel#handle_joined must accept",
        "joined_needs_a_third_parameter_before_a_splat"      => "HookChannel#handle_joined must accept",
        "joined_needs_a_named_argument"                      => "HookChannel#handle_joined must accept",
        "joined_needs_a_named_argument_after_a_splat"        => "HookChannel#handle_joined must accept",
        "joined_takes_one_positional_argument"               => "HookChannel#handle_joined must accept",
        "joined_takes_a_splat_of_strings"                    => "HookChannel#handle_joined must accept",
        "joined_needs_a_block"                               => "HookChannel#handle_joined must accept",
        "joined_takes_a_union_without_message"               => "HookChannel#handle_joined must accept",
        "joined_takes_a_nested_union_without_message"        => "HookChannel#handle_joined must accept",
        "joined_takes_a_union_of_the_apps_own"               => "Chat::Channel#handle_joined must accept",
        "joined_takes_a_generic"                             => "HookChannel#handle_joined must accept",
        "joined_takes_a_string_below_a_good_parent"          => "HookChannel#handle_joined must accept",
        "joined_in_a_module"                                 => "HookFromAModule#handle_joined must accept",
        "joined_takes_an_app_request"                        => "Chat::Channel#handle_joined must accept",
        "joined_takes_an_app_message"                        => "Chat::Channel#handle_joined must accept",
        "joined_takes_an_app_socket"                         => "Chat::Channel#handle_joined must accept",
        "joined_takes_the_message_of_another_amber"          => "Town::Hall::Channel#handle_joined must accept",
        "joined_takes_an_included_amber"                     => "DirectoryChannel#handle_joined must accept",
        "joined_takes_a_private_amber"                       => "Annex::Channel#handle_joined must accept",
        "joined_takes_an_amber_included_around_it"           => "Square::Channel#handle_joined must accept",
        "joined_takes_the_channels_own_amber"                => "OwnAmberChannel#handle_joined must accept",
        "joined_takes_the_files_private_amber"               => "PrivateAmberChannel#handle_joined must accept",
        "joined_takes_the_amber_of_a_private_namesake"       => "Depot::Channel#handle_joined must accept",
        "joined_in_a_generic_channel"                        => "GenericChannel(String)#handle_joined must accept",
        "joined_in_a_generic_parent"                         => "GenericBaseChannel(String)#handle_joined must accept",
        "joined_in_a_generic_module"                         => "GenericHook(String)#handle_joined must accept",
        "message_takes_a_string"                             => "abstract `def Amber::WebSockets::Channel#handle_message(client_socket : ClientSocket, msg : Message)` must be implemented by HookChannel",
        "message_takes_one_socket_class"                     => "abstract `def Amber::WebSockets::Channel#handle_message(client_socket : ClientSocket, msg : Message)` must be implemented by HookChannel",
        "message_without_nil"                                => "this method overrides Amber::WebSockets::Channel#handle_message(client_socket : ClientSocket, msg : Message) which has an explicit return type of Nil",
        "message_takes_the_short_message"                    => "HookChannel#handle_message must accept",
        "message_takes_a_string_below_a_good_parent"         => "HookChannel#handle_message must accept every (client_socket : ::Amber::WebSockets::ClientSocket, msg : ::Amber::WebSockets::Message): leave both untyped or write these names with the leading `::`; a message that it does not take would go to another hook or to none",
        "message_takes_a_nested_union_without_message"       => "HookChannel#handle_message must accept",
        "message_takes_one_socket_class_below_a_good_parent" => "HookChannel#handle_message must accept",
        "message_takes_an_app_message_below_a_good_parent"   => "Chat::Channel#handle_message must accept",
        "message_takes_a_string_beside_a_good_module"        => "HookChannel#handle_message must accept",
        "message_in_a_parent"                                => "HookBaseChannel#handle_message must accept",
        "message_in_a_module"                                => "HookFromAModule#handle_message must accept",
        "message_in_a_generic_channel"                       => "GenericChannel(String)#handle_message must accept",
      }.each do |flag, reason|
        it "fails to compile with #{flag}" do
          compiled, output = type_check_channel_hook(flag)
          compiled.should be_false
          output.should contain reason
        end
      end
    end

    it "compiles the same app without a flag that breaks a hook" do
      compiled, output = type_check_channel_hook("no_broken_hook")
      # A compiler run from its source tree names itself in the first line.
      output.lines.reject(&.starts_with?("Using compiled compiler at ")).should eq [] of String
      compiled.should be_true
    end
  end
end
