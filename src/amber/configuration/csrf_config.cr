require "yaml"
require "set"
require "../exceptions/configuration_error"
require "./csrf_origin"

module Amber::Configuration
  # Lists the additional origins that may submit a CSRF token.
  #
  # ```yaml
  # csrf:
  #   trusted_origins: ["https://editor.example"]
  # ```
  class CSRFConfig
    include YAML::Serializable
    include YAML::Serializable::Strict

    # See decision 0074 for the default and request origin.
    @[YAML::Field(key: "trusted_origins")]
    @list_of_trusted_origins : Array(String) = [] of String

    @[YAML::Field(ignore: true)]
    @trusted : Set(CSRFOrigin) = Set(CSRFOrigin).new

    # Starts with an empty trust list.
    def initialize
    end

    # Validates each entry while loading the application's YAML.
    def after_initialize : Nil
      @trusted = parse_origins(@list_of_trusted_origins)
    end

    # Returns a copy of the configured origins.
    def trusted_origins : Array(String)
      @list_of_trusted_origins.dup
    end

    # Replaces the trusted origins after every entry passes validation.
    # Raises `Amber::Exceptions::ConfigurationError` naming the invalid entry.
    def trusted_origins=(list_of_origins : Array(String)) : Array(String)
      entries = list_of_origins.dup
      parsed = parse_origins(entries)
      @list_of_trusted_origins = entries
      @trusted = parsed
      list_of_origins
    end

    # :nodoc:
    def trusts?(origin : CSRFOrigin) : Bool
      @trusted.includes?(origin)
    end

    private def parse_origins(list_of_origins : Array(String)) : Set(CSRFOrigin)
      parsed = Set(CSRFOrigin).new
      list_of_origins.each do |entry|
        unless origin = CSRFOrigin.parse(entry)
          raise Amber::Exceptions::ConfigurationError.new(
            "Invalid csrf.trusted_origins entry #{entry.inspect}. Expected an HTTP or HTTPS origin with an optional port."
          )
        end
        parsed << origin
      end
      parsed
    end
  end
end
