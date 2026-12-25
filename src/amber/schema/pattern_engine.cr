module Amber::Schema
  # Runs the string patterns a schema declares with `pattern:`, `filename_pattern:`
  # or a custom `format:`.
  #
  # The `field` macro calls `use_regex` for a field that declares one, so only those
  # applications compile `Regex` and link a regex engine.
  module PatternEngine
    class MissingEngineError < Exception
    end

    @@matcher : Proc(String, String, Bool)?

    def self.use_regex : Nil
      @@matcher = ->(pattern : String, text : String) { matches?(Regex.new(pattern), text) }
    end

    # Returns whether *text* matches *pattern*. Text that is not valid UTF-8
    # matches no pattern, where `Regex#matches?` raises `ArgumentError`. A
    # `Regex` with `Regex::CompileOptions::MATCH_INVALID_UTF` reads such text
    # and decides itself.
    #
    # Compiles only in an app that passes a `Regex`, so other apps link no regex engine.
    def self.matches?(pattern : Regex, text : String) : Bool
      return false unless text.valid_encoding? || pattern.options.match_invalid_utf?

      pattern.matches?(text)
    end

    # Returns whether *text* matches the regular expression in *pattern*, and
    # false when *text* is not valid UTF-8. Raises `MissingEngineError` when no
    # declared field called `use_regex`.
    def self.matches?(pattern : String, text : String) : Bool
      matcher = @@matcher
      unless matcher
        raise MissingEngineError.new(
          "A schema pattern needs the regex engine. Declare it with the `field` macro, or call Amber::Schema::PatternEngine.use_regex at boot."
        )
      end

      matcher.call(pattern, text)
    end
  end
end
