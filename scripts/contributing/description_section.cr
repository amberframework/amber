module Contributing
  # One `## Heading` section of a pull request description, with HTML
  # comments already removed from its body.
  record DescriptionSection, heading : String, body : String do
    # Returns the body with every run of whitespace collapsed to one space.
    def normalized_body : String
      body.split.join(' ')
    end

    # Returns true when the body holds no text at all.
    def blank? : Bool
      body.strip.empty?
    end
  end
end
