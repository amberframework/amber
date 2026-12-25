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

    context "just past the boundary: a hook Amber could not call" do
      {
        "joined_takes_a_string"          => "HookChannel#handle_joined must accept (client_socket : Amber::WebSockets::ClientSocket, message : Amber::WebSockets::Message)",
        "joined_takes_one_socket_class"  => "HookChannel#handle_joined must accept",
        "joined_takes_one_parameter"     => "HookChannel#handle_joined must accept",
        "joined_needs_a_third_parameter" => "HookChannel#handle_joined must accept",
        "joined_in_a_parent"             => "HookBaseChannel#handle_joined must accept",
        "message_takes_a_string"         => "abstract `def Amber::WebSockets::Channel#handle_message(client_socket : ClientSocket, msg : Message)` must be implemented by HookChannel",
        "message_takes_one_socket_class" => "abstract `def Amber::WebSockets::Channel#handle_message(client_socket : ClientSocket, msg : Message)` must be implemented by HookChannel",
        "message_without_nil"            => "this method overrides Amber::WebSockets::Channel#handle_message(client_socket : ClientSocket, msg : Message) which has an explicit return type of Nil",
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
