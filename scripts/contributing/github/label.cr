require "json"

module Contributing
  module Github
    # A label on an issue or a pull request.
    struct Label
      include JSON::Serializable

      getter name : String

      def initialize(@name : String)
      end
    end
  end
end
