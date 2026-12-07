require "base64"
require "yaml"

module Amber
  module Router
    module Flash
      def self.from_session(flash_content)
        FlashStore.from_session(flash_content)
      end

      class FlashStore
        @store : Hash(String, String)
        forward_missing_to @store

        # The session form of a flash with no messages.
        EMPTY_SESSION_JSON = "{}"

        def self.from_session(json)
          return new if json == EMPTY_SESSION_JSON

          flash = new
          values = JSON.parse(json)
          values.as_h.each { |k, v| flash[k.to_s] = v.to_s }
          flash
        rescue e : JSON::ParseException
          new
        end

        def initialize
          @store = {} of String => String
          @read = Set(String).new
          @now = Set(String).new
        end

        # Returns the message under *key*, or `nil`, and marks it as read so
        # it is not carried to the next request.
        def fetch(key : String | Symbol) : String?
          fetch(key, nil)
        end

        # Returns the message under *key*, or *default_value*, and marks it
        # as read so it is not carried to the next request.
        def fetch(key : String | Symbol, default_value : String?) : String?
          key_name = key.to_s
          @read << key_name
          @store.fetch(key_name, default_value)
        end

        # Sets the message under *key* for the next request. A message
        # written after the old one was read, or after `now`, is carried.
        def []=(key : String | Symbol, value : String) : String
          key_name = key.to_s
          @read.delete(key_name)
          @now.delete(key_name)
          @store[key_name] = value
        end

        # Returns the message under *key*, or `nil`, and marks it as read.
        def []?(key : String | Symbol) : String?
          fetch(key, nil)
        end

        # Returns the message under *key*, or `nil` when none is set, and
        # marks it as read. Like `#[]?`, it never raises for a missing key,
        # so `notice` and `alert` read as `nil` when unset.
        def [](key : String | Symbol) : String?
          fetch(key, nil)
        end

        # Sets every message in *messages* as `[]=` does.
        def merge!(messages : Hash(String, String)) : self
          messages.each { |key, value| self[key] = value }
          self
        end

        def each(&)
          @store.each do |key, value|
            yield({key, value})
            @read << key
          end
        end

        # Sets the message under *key* for this request only.
        def now(key : String | Symbol, value : String) : String
          self[key] = value
          @now << key.to_s
          value
        end

        # Carries the message under *key* to the next request even though it
        # was read or set with `now`; with no *key*, carries every message,
        # including messages set with `now`.
        def keep(key : String | Symbol | Nil = nil) : Nil
          if key
            key_name = key.to_s
            @read.delete(key_name)
            @now.delete(key_name)
          else
            @read.clear
            @now.clear
          end
        end

        def alert : String?
          self[:alert]
        end

        def alert=(message : String) : String
          self[:alert] = message
        end

        def notice : String?
          self[:notice]
        end

        def notice=(message : String) : String
          self[:notice] = message
        end

        def to_session
          return EMPTY_SESSION_JSON if @store.empty?

          @store.reject { |key, _| @read.includes?(key) || @now.includes?(key) }.to_json
        end
      end
    end
  end
end
