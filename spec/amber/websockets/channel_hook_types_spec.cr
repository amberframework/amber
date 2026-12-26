require "../../spec_helper"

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
  def handle_joined(client_socket : Amber::WebSockets::ClientSocket, message : Amber::WebSockets::Message) : Nil
    list_of_joins << message.topic
  end
end

private class WiderJoinChannel < CountingJoinChannel
  def handle_joined(client_socket : Amber::WebSockets::ClientSocket?, message : Amber::WebSockets::Message | String, reason : String = "none") : Nil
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

  def handle_joined(client_socket, message : Amber::WebSockets::Message) : Nil
    list_of_joins << message.topic
  end
end

private class InheritedJoinChannel < TypedJoinChannel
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
    }.each do |description, channel_class|
      it "calls a handle_joined with #{description}" do
        _, socket = create_user_socket
        channel = channel_class.new("room:1")
        channel.subscribe_to_channel(socket, join).should be_true
        channel.list_of_joins.should eq ["room:1"]
      end
    end

    context "just past the boundary: a hook that would leave a join unchecked" do
      {
        "joined_takes_a_string"                         => "HookChannel#handle_joined must accept every (client_socket : Amber::WebSockets::ClientSocket, message : Amber::WebSockets::Message): leave both untyped or write these full names; a join that it does not take would be accepted without its check",
        "joined_takes_one_socket_class"                 => "HookChannel#handle_joined must accept",
        "joined_takes_one_parameter"                    => "HookChannel#handle_joined must accept",
        "joined_needs_a_third_parameter"                => "HookChannel#handle_joined must accept",
        "joined_in_a_parent"                            => "HookBaseChannel#handle_joined must accept",
        "joined_needs_a_third_parameter_before_a_splat" => "HookChannel#handle_joined must accept",
        "joined_needs_a_named_argument"                 => "HookChannel#handle_joined must accept",
        "joined_needs_a_named_argument_after_a_splat"   => "HookChannel#handle_joined must accept",
        "joined_takes_one_positional_argument"          => "HookChannel#handle_joined must accept",
        "joined_takes_a_splat_of_strings"               => "HookChannel#handle_joined must accept",
        "joined_needs_a_block"                          => "HookChannel#handle_joined must accept",
        "joined_takes_a_union_without_message"          => "HookChannel#handle_joined must accept",
        "joined_takes_a_generic"                        => "HookChannel#handle_joined must accept",
        "joined_takes_a_string_below_a_good_parent"     => "HookChannel#handle_joined must accept",
        "joined_in_a_module"                            => "HookFromAModule#handle_joined must accept",
        "joined_takes_an_app_request"                   => "Chat::Channel#handle_joined must accept",
        "joined_takes_an_app_message"                   => "Chat::Channel#handle_joined must accept",
        "joined_takes_an_app_socket"                    => "Chat::Channel#handle_joined must accept",
        "joined_takes_the_message_of_another_amber"     => "Town::Hall::Channel#handle_joined must accept every (client_socket : ::Amber::WebSockets::ClientSocket, message : ::Amber::WebSockets::Message): leave both untyped or write these full names;",
        "joined_takes_an_included_amber"                => "DirectoryChannel#handle_joined must accept every (client_socket : ::Amber::",
        "joined_takes_a_private_amber"                  => "Annex::Channel#handle_joined must accept every (client_socket : ::Amber::",
        "joined_takes_an_amber_included_around_it"      => "Square::Channel#handle_joined must accept every (client_socket : ::Amber::",
        "joined_takes_the_channels_own_amber"           => "OwnAmberChannel#handle_joined must accept every (client_socket : ::Amber::",
        "message_takes_a_string"                        => "abstract `def Amber::WebSockets::Channel#handle_message(client_socket : ClientSocket, msg : Message)` must be implemented by HookChannel",
        "message_takes_one_socket_class"                => "abstract `def Amber::WebSockets::Channel#handle_message(client_socket : ClientSocket, msg : Message)` must be implemented by HookChannel",
        "message_without_nil"                           => "this method overrides Amber::WebSockets::Channel#handle_message(client_socket : ClientSocket, msg : Message) which has an explicit return type of Nil",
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
