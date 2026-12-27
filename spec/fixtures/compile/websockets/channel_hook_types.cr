# A small app with one channel. The flag chooses the hook the channel gets;
# channel_hook_types_spec.cr type-checks it once per flag.
require "../../../../src/amber"
require "./private_amber_channels"

struct HookSocket < Amber::WebSockets::ClientSocket
  channel "room:*", HookChannel
  channel "town:*", Town::Hall::Channel
  channel "directory:*", DirectoryChannel
  channel "annex:*", Annex::Channel
  channel "square:*", Square::Channel
  channel "own:*", OwnAmberChannel
  channel "file:*", PrivateAmberChannel
  channel "namesake:*", PrivateNamespaceChannel
  channel "generic:*", GenericChannel(String)

  def on_connect : Bool
    true
  end
end

module HookOfEveryChannel
  def handle_joined(client_socket, message) : Nil
  end
end

# An app that reopens Amber's own class.
abstract class Amber::WebSockets::Channel
  {% if flag?(:joined_in_a_reopened_channel) %}
    def handle_joined(client_socket, message) : Nil
    end
  {% elsif flag?(:message_in_a_reopened_channel) %}
    def handle_message(client_socket, msg) : Nil
    end
  {% elsif flag?(:joined_in_a_module_of_every_channel) %}
    include HookOfEveryChannel
  {% elsif flag?(:joined_is_a_class_method_of_a_reopened_channel) %}
    def self.handle_joined(client_socket, message) : Nil
    end
  {% end %}
end

# Modules that a channel, a parent or another module extends, so their instance
# methods become class methods there.
module ExtendedHook
  {% if flag?(:joined_in_an_extended_module) || flag?(:joined_in_a_module_that_an_included_module_extends) || flag?(:joined_in_a_module_that_an_extended_module_extends) %}
    def handle_joined(client_socket, message) : Nil
    end
  {% elsif flag?(:joined_in_an_extended_module_that_extends_itself) %}
    extend self

    def handle_joined(client_socket, message) : Nil
    end
  {% elsif flag?(:joined_is_a_class_method_of_an_extended_module) %}
    def self.handle_joined(client_socket, message) : Nil
    end
  {% elsif flag?(:message_in_an_extended_module) %}
    def handle_message(client_socket, msg) : Nil
    end
  {% end %}
end

module ExtendedGenericHook(T)
  def handle_joined(client_socket, message : T) : Nil
  end
end

module ExtendsAHook
  extend ExtendedHook
end

module HookFromAModule
  {% if flag?(:joined_is_a_class_method_of_a_module) %}
    def self.handle_joined(client_socket, message) : Nil
    end
  {% elsif flag?(:message_is_a_class_method_of_a_module) %}
    def self.handle_message(client_socket, msg) : Nil
    end
  {% elsif flag?(:joined_in_a_module_that_an_included_module_extends) %}
    extend ExtendedHook
  {% elsif flag?(:joined_in_a_module) %}
    def handle_joined(client_socket, message : String) : Nil
    end
  {% elsif flag?(:joined_is_abstract_in_a_module) %}
    abstract def handle_joined(client_socket : ::Amber::WebSockets::ClientSocket, message : ::Amber::WebSockets::Message) : Nil
  {% elsif flag?(:message_is_abstract_below_a_good_parent) %}
    abstract def handle_message(client_socket, msg) : Nil
  {% elsif flag?(:message_in_a_module) %}
    def handle_message(client_socket, msg : String) : Nil
    end
  {% elsif flag?(:message_takes_a_string_beside_a_good_module) %}
    def handle_message(client_socket, msg) : Nil
    end
  {% end %}
end

abstract class HookBaseChannel < Amber::WebSockets::Channel
  {% if flag?(:joined_is_a_class_method_of_a_parent) %}
    def self.handle_joined(client_socket, message) : Nil
    end
  {% elsif flag?(:message_is_a_class_method_of_a_parent) %}
    def self.handle_message(client_socket, msg) : Nil
    end
  {% elsif flag?(:joined_in_a_generic_module_that_a_parent_extends) %}
    extend ExtendedGenericHook(String)
  {% elsif flag?(:joined_in_a_parent) %}
    def handle_joined(client_socket, message : String) : Nil
    end
  {% elsif flag?(:joined_takes_a_string_below_a_good_parent) %}
    def handle_joined(client_socket, message) : Nil
    end
  {% elsif flag?(:joined_is_abstract_in_a_parent) %}
    abstract def handle_joined(client_socket : ::Amber::WebSockets::ClientSocket, message : ::Amber::WebSockets::Message) : Nil
  {% elsif flag?(:message_in_a_parent) %}
    def handle_message(client_socket, msg : String) : Nil
    end
  {% elsif flag?(:message_takes_a_string_below_a_good_parent) || flag?(:message_takes_one_socket_class_below_a_good_parent) || flag?(:message_takes_a_nested_union_without_message) || flag?(:message_takes_named_strings_below_a_good_parent) || flag?(:message_is_abstract_below_a_good_parent) %}
    def handle_message(client_socket, msg) : Nil
    end
  {% end %}
end

class HookChannel < HookBaseChannel
  include HookFromAModule

  {% if flag?(:message_takes_a_string) || flag?(:message_takes_a_string_below_a_good_parent) || flag?(:message_takes_a_string_beside_a_good_module) %}
    def handle_message(client_socket, msg : String) : Nil
    end
  {% elsif flag?(:message_takes_one_socket_class) || flag?(:message_takes_one_socket_class_below_a_good_parent) %}
    def handle_message(client_socket : HookSocket, msg) : Nil
    end
  {% elsif flag?(:message_takes_a_nested_union_without_message) %}
    def handle_message(client_socket, msg : ((String | Int32) | ::Union(Nil, Array(::Amber::WebSockets::Message)))?) : Nil
    end
  {% elsif flag?(:message_takes_the_short_message) %}
    def handle_message(client_socket, msg : Amber::WebSockets::Message) : Nil
    end
  {% elsif flag?(:message_takes_named_strings_below_a_good_parent) %}
    def handle_message(client_socket, msg, **options : String) : Nil
    end
  {% elsif flag?(:message_has_a_second_overload_for_a_string) %}
    def handle_message(client_socket, msg : String) : Nil
    end

    def handle_message(client_socket, msg) : Nil
    end
  {% elsif flag?(:message_is_abstract_below_a_good_parent) %}
  {% elsif flag?(:message_without_nil) %}
    def handle_message(client_socket, msg)
    end
  {% else %}
    def handle_message(client_socket, msg) : Nil
    end
  {% end %}

  {% if flag?(:joined_takes_a_string) || flag?(:joined_takes_a_string_below_a_good_parent) %}
    def handle_joined(client_socket, message : String) : Nil
    end
  {% elsif flag?(:joined_takes_one_socket_class) %}
    def handle_joined(client_socket : HookSocket, message) : Nil
    end
  {% elsif flag?(:joined_takes_the_short_message) %}
    def handle_joined(client_socket, message : Amber::WebSockets::Message) : Nil
    end
  {% elsif flag?(:joined_takes_the_short_socket) %}
    def handle_joined(client_socket : Amber::WebSockets::ClientSocket, message) : Nil
    end
  {% elsif flag?(:joined_takes_one_parameter) %}
    def handle_joined(client_socket) : Nil
    end
  {% elsif flag?(:joined_needs_a_third_parameter) %}
    def handle_joined(client_socket, message, topic) : Nil
    end
  {% elsif flag?(:joined_needs_a_third_parameter_before_a_splat) %}
    def handle_joined(client_socket, message, topic, *rest) : Nil
    end
  {% elsif flag?(:joined_needs_a_named_argument) %}
    def handle_joined(client_socket, message, *, strict) : Nil
    end
  {% elsif flag?(:joined_needs_a_named_argument_after_a_splat) %}
    def handle_joined(*arguments, strict) : Nil
    end
  {% elsif flag?(:joined_takes_one_positional_argument) %}
    def handle_joined(client_socket, *, message = nil) : Nil
    end
  {% elsif flag?(:joined_takes_a_splat_of_strings) %}
    def handle_joined(client_socket, *messages : String) : Nil
    end
  {% elsif flag?(:joined_needs_a_block) %}
    def handle_joined(client_socket, message, &) : Nil
    end
  {% elsif flag?(:joined_takes_a_union_without_message) %}
    def handle_joined(client_socket, message : String | Nil) : Nil
    end
  {% elsif flag?(:joined_takes_a_nested_union_without_message) %}
    def handle_joined(client_socket, message : ((String | Int32) | ::Union(Nil, Array(::Amber::WebSockets::Message)))?) : Nil
    end
  {% elsif flag?(:joined_takes_a_third_parameter_with_a_default) %}
    def handle_joined(client_socket, message, reason : String = "none") : Nil
    end
  {% elsif flag?(:joined_takes_any_splat) %}
    def handle_joined(*arguments) : Nil
    end
  {% elsif flag?(:joined_takes_a_splat_after_both) %}
    def handle_joined(client_socket, message, *rest) : Nil
    end
  {% elsif flag?(:joined_takes_a_splat_of_strings_after_both) %}
    def handle_joined(client_socket, message, *roles : String) : Nil
    end
  {% elsif flag?(:joined_takes_named_arguments) %}
    def handle_joined(client_socket, message, **options) : Nil
    end
  {% elsif flag?(:joined_takes_named_strings) %}
    def handle_joined(client_socket, message, **options : String) : Nil
    end
  {% elsif flag?(:joined_takes_a_union_with_message) %}
    def handle_joined(client_socket, message : ::Amber::WebSockets::Message | String) : Nil
    end
  {% elsif flag?(:joined_takes_a_free_variable) %}
    def handle_joined(client_socket, message : Array(T)) : Nil forall T
    end
  {% elsif flag?(:joined_has_a_second_overload_for_a_string) %}
    def handle_joined(client_socket, message : String) : Nil
    end

    def handle_joined(client_socket, message) : Nil
    end
  {% elsif flag?(:joined_is_declared_twice_with_good_types) %}
    def handle_joined(client_socket : ::Amber::WebSockets::ClientSocket, message : ::Amber::WebSockets::Message) : Nil
    end

    def handle_joined(client_socket, message) : Nil
    end
  {% elsif flag?(:joined_takes_a_generic) %}
    def handle_joined(client_socket, message : Array(String)) : Nil
    end
  {% elsif flag?(:joined_is_a_class_method) %}
    def self.handle_joined(client_socket, message) : Nil
      raise "members only"
    end
  {% elsif flag?(:joined_is_a_private_class_method_with_a_block) %}
    private def self.handle_joined(client_socket : String, *rest, **options, &) : Nil
    end
  {% elsif flag?(:joined_is_a_protected_class_method_without_parameters) %}
    protected def self.handle_joined : Nil
    end
  {% elsif flag?(:joined_is_a_class_method_of_a_channel_opened_again) %}
    def handle_joined(client_socket, message) : Nil
    end
  {% elsif flag?(:joined_in_an_extended_module) || flag?(:joined_in_an_extended_module_that_extends_itself) || flag?(:joined_is_a_class_method_of_an_extended_module) || flag?(:message_in_an_extended_module) %}
    extend ExtendedHook
  {% elsif flag?(:joined_in_a_module_that_an_extended_module_extends) %}
    extend ExtendsAHook
  {% elsif flag?(:message_is_a_class_method) %}
    def self.handle_message(client_socket, msg) : Nil
    end
  {% end %}
end

class HookChannel
  {% if flag?(:joined_is_a_class_method_of_a_channel_opened_again) %}
    def self.handle_joined(client_socket, message) : Nil
    end
  {% end %}
end

# The app's own names for its types, which Amber's namespace knows differently
# or not at all.
module Chat
  class Request
  end

  class Message
  end

  class Union(T)
  end

  struct Guest < Amber::WebSockets::ClientSocket
    channel "chat:*", Channel

    def on_connect : Bool
      true
    end
  end

  abstract class BaseChannel < Amber::WebSockets::Channel
    def handle_message(client_socket, msg) : Nil
    end
  end

  class Channel < BaseChannel
    {% if flag?(:message_takes_an_app_message_below_a_good_parent) %}
      def handle_message(client_socket, msg : Message) : Nil
      end
    {% elsif flag?(:joined_takes_an_app_request) %}
      def handle_joined(client_socket, message : Request) : Nil
      end
    {% elsif flag?(:joined_takes_a_union_of_the_apps_own) %}
      def handle_joined(client_socket, message : Union(::Amber::WebSockets::Message)) : Nil
      end
    {% elsif flag?(:joined_takes_an_app_message) %}
      def handle_joined(client_socket, message : Message) : Nil
      end
    {% elsif flag?(:joined_takes_an_app_socket) %}
      def handle_joined(client_socket : Guest, message) : Nil
      end
    {% end %}
  end
end

# Five places where `Amber::WebSockets::Message` is the app's own class: a
# namespace around the channel, a module the channel includes, a private
# namespace, a module that the namespace includes, and the channel itself.
module Town
  module Amber
    module WebSockets
      class Message
      end
    end
  end

  module Hall
    class Channel < ::Amber::WebSockets::Channel
      def handle_message(client_socket, msg) : Nil
      end

      {% if flag?(:joined_takes_the_message_of_another_amber) %}
        def handle_joined(client_socket, message : Amber::WebSockets::Message) : Nil
        end
      {% else %}
        def handle_joined(client_socket : ::Amber::WebSockets::ClientSocket, message : ::Amber::WebSockets::Message) : Nil
        end
      {% end %}
    end
  end
end

module Directory
  module Amber
    module WebSockets
      class Message
      end
    end
  end
end

class DirectoryChannel < ::Amber::WebSockets::Channel
  include Directory

  def handle_message(client_socket, msg) : Nil
  end

  {% if flag?(:joined_takes_an_included_amber) %}
    def handle_joined(client_socket, message : Amber::WebSockets::Message) : Nil
    end
  {% else %}
    def handle_joined(client_socket : ::Amber::WebSockets::ClientSocket, message : ::Amber::WebSockets::Message) : Nil
    end
  {% end %}
end

private module Annex
  module Amber
    module WebSockets
      class Message
      end
    end
  end

  class Channel < ::Amber::WebSockets::Channel
    def handle_message(client_socket, msg) : Nil
    end

    {% if flag?(:joined_takes_a_private_amber) %}
      def handle_joined(client_socket, message : Amber::WebSockets::Message) : Nil
      end
    {% else %}
      def handle_joined(client_socket : ::Amber::WebSockets::ClientSocket, message : ::Amber::WebSockets::Message) : Nil
      end
    {% end %}
  end
end

module Square
  include Directory

  class Channel < ::Amber::WebSockets::Channel
    def handle_message(client_socket, msg) : Nil
    end

    {% if flag?(:joined_takes_an_amber_included_around_it) %}
      def handle_joined(client_socket, message : Amber::WebSockets::Message) : Nil
      end
    {% else %}
      def handle_joined(client_socket : ::Amber::WebSockets::ClientSocket, message : ::Amber::WebSockets::Message) : Nil
      end
    {% end %}
  end
end

class OwnAmberChannel < ::Amber::WebSockets::Channel
  module Amber
    module WebSockets
      class Message
      end
    end
  end

  def handle_message(client_socket, msg) : Nil
  end

  {% if flag?(:joined_takes_the_channels_own_amber) %}
    def handle_joined(client_socket, message : Amber::WebSockets::Message) : Nil
    end
  {% else %}
    def handle_joined(client_socket : ::Amber::WebSockets::ClientSocket, message : ::Amber::WebSockets::Message) : Nil
    end
  {% end %}
end

# A public namesake of the private module in private_amber_channels.cr.
module Depot
end

module GenericHook(T)
  {% if flag?(:joined_is_a_class_method_of_a_generic_module) %}
    def self.handle_joined(client_socket, message : T) : Nil
    end
  {% elsif flag?(:joined_in_a_generic_module) %}
    def handle_joined(client_socket, message : T) : Nil
    end
  {% end %}
end

abstract class GenericBaseChannel(T) < Amber::WebSockets::Channel
  def handle_message(client_socket, msg) : Nil
  end

  {% if flag?(:joined_is_a_class_method_of_a_generic_parent) %}
    def self.handle_joined(client_socket, message : T) : Nil
    end
  {% elsif flag?(:joined_in_a_generic_parent) %}
    def handle_joined(client_socket, message : T) : Nil
    end
  {% end %}
end

class GenericChannel(T) < GenericBaseChannel(T)
  include GenericHook(T)

  {% if flag?(:message_in_a_generic_channel) %}
    def handle_message(client_socket, msg : T) : Nil
    end
  {% elsif flag?(:joined_in_a_generic_channel) %}
    def handle_joined(client_socket, message : T) : Nil
    end
  {% else %}
    def handle_joined(client_socket : ::Amber::WebSockets::ClientSocket, message : ::Amber::WebSockets::Message) : Nil
    end
  {% end %}
end

Amber::Server.configure { }
Amber::Server.router.draw :web { websocket "/hooks", HookSocket }
