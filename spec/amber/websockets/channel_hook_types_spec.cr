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

private class DefaultValueJoinChannel < CountingJoinChannel
  def handle_joined(client_socket, message = nil) : Nil
    list_of_joins << message.topic if message
  end
end

private abstract class AbstractJoinChannel < CountingJoinChannel
  abstract def handle_joined(client_socket, message) : Nil
end

private class DefinedAbstractJoinChannel < AbstractJoinChannel
  def handle_joined(client_socket, message) : Nil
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

describe Amber::WebSockets::Channel do
  describe "the types of its hooks" do
    join = Amber::WebSockets::Message.new("join", "room:1")

    {
      "untyped parameters"             => UntypedJoinChannel,
      "ClientSocket and Message"       => TypedJoinChannel,
      "an included module's hook"      => IncludedJoinChannel,
      "a call of the default"          => SuperJoinChannel,
      "a default value"                => DefaultValueJoinChannel,
      "an abstract one above it"       => DefinedAbstractJoinChannel,
      "a parent's typed handle_joined" => InheritedJoinChannel,
      "a generic channel around it"    => GenericJoinChannel(String),
      "types in a generic channel"     => TypedGenericJoinChannel(String),
      "a generic parent's hook"        => GenericParentJoinChannel,
      "a generic module's hook"        => GenericModuleJoinChannel,
      "Enumerable(Int32) beside it"    => EnumerableJoinChannel,
      "a generic helper beside it"     => RoomStoreJoinChannel,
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
      "untyped parameters"         => UntypedMessageChannel,
      "ClientSocket and Message"   => TypedMessageChannel,
      "types in a generic channel" => GenericMessageChannel(String),
      "a generic module's hook"    => GenericModuleMessageChannel,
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
        "joined_takes_a_string"                              => "HookChannel#handle_joined must be declared once, as `def handle_joined(client_socket, message) : Nil`, in a channel, a parent or a module of a channel. A type on a parameter is written `::Amber::WebSockets::ClientSocket` or `::Amber::WebSockets::Message`. Give a helper with other parameters another name. Otherwise a join could be accepted without its check.",
        "joined_takes_one_socket_class"                      => "HookChannel#handle_joined must be declared once",
        "joined_takes_the_short_message"                     => "HookChannel#handle_joined must be declared once",
        "joined_takes_the_short_socket"                      => "HookChannel#handle_joined must be declared once",
        "joined_takes_one_parameter"                         => "HookChannel#handle_joined must be declared once",
        "joined_needs_a_third_parameter"                     => "HookChannel#handle_joined must be declared once",
        "joined_in_a_parent"                                 => "HookBaseChannel#handle_joined must be declared once",
        "joined_needs_a_third_parameter_before_a_splat"      => "HookChannel#handle_joined must be declared once",
        "joined_needs_a_named_argument"                      => "HookChannel#handle_joined must be declared once",
        "joined_needs_a_named_argument_after_a_splat"        => "HookChannel#handle_joined must be declared once",
        "joined_takes_one_positional_argument"               => "HookChannel#handle_joined must be declared once",
        "joined_takes_a_splat_of_strings"                    => "HookChannel#handle_joined must be declared once",
        "joined_needs_a_block"                               => "HookChannel#handle_joined must be declared once",
        "joined_takes_a_union_without_message"               => "HookChannel#handle_joined must be declared once",
        "joined_takes_a_nested_union_without_message"        => "HookChannel#handle_joined must be declared once",
        "joined_takes_a_union_of_the_apps_own"               => "Chat::Channel#handle_joined must be declared once",
        "joined_takes_a_generic"                             => "HookChannel#handle_joined must be declared once",
        "joined_takes_a_string_below_a_good_parent"          => "HookChannel#handle_joined must be declared once",
        "joined_in_a_module"                                 => "HookFromAModule#handle_joined must be declared once",
        "joined_takes_an_app_request"                        => "Chat::Channel#handle_joined must be declared once",
        "joined_takes_an_app_message"                        => "Chat::Channel#handle_joined must be declared once",
        "joined_takes_an_app_socket"                         => "Chat::Channel#handle_joined must be declared once",
        "joined_takes_the_message_of_another_amber"          => "Town::Hall::Channel#handle_joined must be declared once",
        "joined_takes_an_included_amber"                     => "DirectoryChannel#handle_joined must be declared once",
        "joined_takes_a_private_amber"                       => "Annex::Channel#handle_joined must be declared once",
        "joined_takes_an_amber_included_around_it"           => "Square::Channel#handle_joined must be declared once",
        "joined_takes_the_channels_own_amber"                => "OwnAmberChannel#handle_joined must be declared once",
        "joined_takes_the_files_private_amber"               => "PrivateAmberChannel#handle_joined must be declared once",
        "joined_takes_the_amber_of_a_private_namesake"       => "Depot::Channel#handle_joined must be declared once",
        "joined_in_a_generic_channel"                        => "GenericChannel(String)#handle_joined must be declared once",
        "joined_in_a_generic_parent"                         => "GenericBaseChannel(String)#handle_joined must be declared once",
        "joined_in_a_generic_module"                         => "GenericHook(String)#handle_joined must be declared once",
        "joined_takes_a_third_parameter_with_a_default"      => "HookChannel#handle_joined must be declared once",
        "joined_takes_any_splat"                             => "HookChannel#handle_joined must be declared once",
        "joined_takes_a_splat_after_both"                    => "HookChannel#handle_joined must be declared once",
        "joined_takes_a_splat_of_strings_after_both"         => "HookChannel#handle_joined must be declared once",
        "joined_takes_named_arguments"                       => "HookChannel#handle_joined must be declared once",
        "joined_takes_named_strings"                         => "HookChannel#handle_joined must be declared once",
        "joined_takes_a_union_with_message"                  => "HookChannel#handle_joined must be declared once",
        "joined_takes_a_free_variable"                       => "HookChannel#handle_joined must be declared once",
        "joined_has_a_second_overload_for_a_string"          => "HookChannel#handle_joined must be declared once",
        "joined_is_declared_twice_with_good_types"           => "HookChannel#handle_joined must be declared once",
        "joined_in_a_reopened_channel"                       => "Amber::WebSockets::Channel#handle_joined must be declared once",
        "joined_in_a_module_of_every_channel"                => "HookOfEveryChannel#handle_joined must be declared once",
        "joined_is_abstract_in_a_module"                     => "HookFromAModule#handle_joined is abstract and HookChannel does not define it. Otherwise a join could be accepted without its check.",
        "message_takes_a_string"                             => "abstract `def Amber::WebSockets::Channel#handle_message(client_socket : ::Amber::WebSockets::ClientSocket, msg : ::Amber::WebSockets::Message)` must be implemented by HookChannel",
        "message_takes_one_socket_class"                     => "abstract `def Amber::WebSockets::Channel#handle_message(client_socket : ::Amber::WebSockets::ClientSocket, msg : ::Amber::WebSockets::Message)` must be implemented by HookChannel",
        "message_without_nil"                                => "this method overrides Amber::WebSockets::Channel#handle_message(client_socket : ::Amber::WebSockets::ClientSocket, msg : ::Amber::WebSockets::Message) which has an explicit return type of Nil",
        "message_takes_the_short_message"                    => "HookChannel#handle_message must be declared once",
        "message_takes_a_string_below_a_good_parent"         => "HookChannel#handle_message must be declared once, as `def handle_message(client_socket, msg) : Nil`, in a channel, a parent or a module of a channel. A type on a parameter is written `::Amber::WebSockets::ClientSocket` or `::Amber::WebSockets::Message`. Give a helper with other parameters another name. Otherwise a message could go to another hook or to none.",
        "message_takes_a_nested_union_without_message"       => "HookChannel#handle_message must be declared once",
        "message_takes_one_socket_class_below_a_good_parent" => "HookChannel#handle_message must be declared once",
        "message_takes_an_app_message_below_a_good_parent"   => "Chat::Channel#handle_message must be declared once",
        "message_takes_a_string_beside_a_good_module"        => "HookChannel#handle_message must be declared once",
        "message_in_a_parent"                                => "HookBaseChannel#handle_message must be declared once",
        "message_in_a_module"                                => "HookFromAModule#handle_message must be declared once",
        "message_in_a_generic_channel"                       => "GenericChannel(String)#handle_message must be declared once",
        "message_takes_named_strings_below_a_good_parent"    => "HookChannel#handle_message must be declared once",
        "message_has_a_second_overload_for_a_string"         => "HookChannel#handle_message must be declared once",
        "message_in_a_reopened_channel"                      => "Amber::WebSockets::Channel#handle_message must be declared once",
        "message_is_abstract_below_a_good_parent"            => "HookFromAModule#handle_message is abstract and HookChannel does not define it. Otherwise a message could go to another hook or to none.",
      }.each do |flag, reason|
        it "fails to compile with #{flag}" do
          compiled, output = type_check_channel_hook(flag)
          compiled.should be_false
          output.should contain reason
        end
      end
    end

    it "leaves an abstract handle_joined of a parent class to Crystal, which refuses it" do
      compiled, output = type_check_channel_hook("joined_is_abstract_in_a_parent")
      compiled.should be_false
      output.should contain "abstract `def HookBaseChannel#handle_joined(client_socket : ::Amber::WebSockets::ClientSocket, message : ::Amber::WebSockets::Message)` must be implemented by HookChannel"
    end

    it "compiles the same app without a flag that breaks a hook" do
      compiled, output = type_check_channel_hook("no_broken_hook")
      # A compiler run from its source tree names itself in the first line.
      output.lines.reject(&.starts_with?("Using compiled compiler at ")).should eq [] of String
      compiled.should be_true
    end
  end
end

private class TwiceDeclaredJoinChannel < CountingJoinChannel
  def handle_joined(client_socket, message) : Nil
    list_of_joins << "earlier"
  end

  def handle_joined(client_socket, message) : Nil
    list_of_joins << "later"
  end
end

private class ExtendedJoinChannel < CountingJoinChannel
  def handle_joined(client_socket, message) : Nil
    list_of_joins << "earlier"
  end

  def handle_joined(client_socket, message) : Nil
    previous_def
    list_of_joins << "later"
  end
end

describe "a channel hook declared again with the same types" do
  {
    "replaces the earlier one"                => {TwiceDeclaredJoinChannel, ["later"]},
    "keeps the earlier one with previous_def" => {ExtendedJoinChannel, ["earlier", "later"]},
  }.each do |description, (channel_class, joins)|
    it description do
      _, socket = create_user_socket
      channel = channel_class.new("room:1")
      channel.subscribe_to_channel(socket, Amber::WebSockets::Message.new("join", "room:1")).should be_true
      channel.list_of_joins.should eq(joins)
    end
  end
end

# Each channel below has its own instance hook and class methods with other
# names, so the build of this file shows that all of them compile together.
private module ChannelHelpers
  def self.handle_joins(client_socket, message) : Nil
  end
end

private module ExtendedHelpers
  def handle_messages(client_socket, msg) : Nil
  end
end

private abstract class HelperBaseChannel(T) < CountingJoinChannel
  class_getter list_of_rooms = [] of String

  def self.handle_join(client_socket, message) : Nil
  end
end

private class HelperJoinChannel < HelperBaseChannel(String)
  include ChannelHelpers
  extend ExtendedHelpers

  # A type inside a channel is no part of the channel's own class methods.
  class Rules
    def self.handle_joined(client_socket, message) : Nil
    end
  end

  def self.handle_joined?(topic : String) : Bool
    topic == "room:1"
  end

  private def self.after_join(client_socket) : Nil
  end

  protected def self.handle_message_of(topic : String) : Nil
  end

  def handle_joined(client_socket, message) : Nil
    list_of_joins << message.topic if self.class.handle_joined?(message.topic)
  end
end

private module SelfExtendedJoinCheck
  extend self

  def handle_joined(client_socket, message) : Nil
    list_of_joins << message.topic
  end
end

private class SelfExtendedModuleJoinChannel < CountingJoinChannel
  include SelfExtendedJoinCheck
end

private abstract class ExtendingBaseChannel < CountingJoinChannel
  extend JoinCheck
end

private class IncludedAndExtendedJoinChannel < ExtendingBaseChannel
  include JoinCheck
end

private def class_method_refused(method : String, instance_method : String, reason : String) : String
  "#{method} must be an instance method, written `def #{instance_method} : Nil` without `self.`. " \
  "Amber never calls a class method of this name. Give a helper another name. Otherwise #{reason}."
end

private def extended_hook_refused(hook : String, extended : String, extender : String, reason : String) : String
  "#{extended}##{hook} must be an instance method of the channel. `extend #{extended}` in #{extender} makes it a class method, " \
  "and Amber never calls a class method of this name. Write `include #{extended}` there. Give a helper another name. Otherwise #{reason}."
end

describe "a channel hook written as a class method" do
  {
    "class methods of other names in the channel, a generic parent and a module" => HelperJoinChannel,
    "an included module that extends itself"                                     => SelfExtendedModuleJoinChannel,
    "a module that is included and extended"                                     => IncludedAndExtendedJoinChannel,
  }.each do |description, channel_class|
    it "leaves an instance hook as it is with #{description}" do
      _, socket = create_user_socket
      channel = channel_class.new("room:1")
      channel.subscribe_to_channel(socket, Amber::WebSockets::Message.new("join", "room:1")).should be_true
      channel.list_of_joins.should eq ["room:1"]
    end
  end

  context "just past the boundary: Amber would never call it" do
    {
      "joined_is_a_class_method"                              => "HookChannel",
      "joined_is_a_private_class_method_with_a_block"         => "HookChannel", # secret-scan-gate:allow (the name of a compile flag)
      "joined_is_a_protected_class_method_without_parameters" => "HookChannel",
      "joined_is_a_class_method_of_a_channel_opened_again"    => "HookChannel",
      "joined_is_a_class_method_of_a_parent"                  => "HookBaseChannel",
      "joined_is_a_class_method_of_a_module"                  => "HookFromAModule",
      "joined_is_a_class_method_of_a_generic_parent"          => "GenericBaseChannel(String)",
      "joined_is_a_class_method_of_a_generic_module"          => "GenericHook(String)",
      "joined_is_a_class_method_of_an_extended_module"        => "ExtendedHook",
      "joined_is_a_class_method_of_a_reopened_channel"        => "Amber::WebSockets::Channel",
    }.each do |flag, type|
      it "fails to compile with #{flag}" do
        compiled, output = type_check_channel_hook(flag)
        compiled.should be_false
        output.should contain class_method_refused("#{type}.handle_joined", "handle_joined(client_socket, message)", "a join could be accepted without its check")
      end
    end

    {
      "message_is_a_class_method"             => "HookChannel",
      "message_is_a_class_method_of_a_parent" => "HookBaseChannel",
      "message_is_a_class_method_of_a_module" => "HookFromAModule",
    }.each do |flag, type|
      it "fails to compile with #{flag} beside an instance method" do
        compiled, output = type_check_channel_hook(flag)
        compiled.should be_false
        output.should contain class_method_refused("#{type}.handle_message", "handle_message(client_socket, msg)", "a message could go to another hook or to none")
      end
    end

    {
      "joined_in_an_extended_module"                       => {"ExtendedHook", "HookChannel"},
      "joined_in_an_extended_module_that_extends_itself"   => {"ExtendedHook", "HookChannel"},
      "joined_in_a_generic_module_that_a_parent_extends"   => {"ExtendedGenericHook(String)", "HookBaseChannel"},
      "joined_in_a_module_that_an_included_module_extends" => {"ExtendedHook", "HookFromAModule"},
      "joined_in_a_module_that_an_extended_module_extends" => {"ExtendedHook", "ExtendsAHook"},
    }.each do |flag, (extended, extender)|
      it "fails to compile with #{flag}" do
        compiled, output = type_check_channel_hook(flag)
        compiled.should be_false
        output.should contain extended_hook_refused("handle_joined", extended, extender, "a join could be accepted without its check")
      end
    end

    it "fails to compile with message_in_an_extended_module" do
      compiled, output = type_check_channel_hook("message_in_an_extended_module")
      compiled.should be_false
      output.should contain extended_hook_refused("handle_message", "ExtendedHook", "HookChannel", "a message could go to another hook or to none")
    end
  end
end
