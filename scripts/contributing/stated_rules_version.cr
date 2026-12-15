module Contributing
  # The rules version a person or a skill wrote after its key.
  module StatedRulesVersion
    # Returns the number *text* starts with, or nil. Code style and bold
    # around it are skipped, and what follows it is ignored, so `5`, `` `5` ``
    # and `5; prepare-pull-request skill version 4` all read as 5.
    def self.leading_number?(text : String) : UInt32?
      digits = text[/\A[\s`*]*(\d+)/, 1]?
      digits ? digits.to_u32? : nil
    end
  end
end
