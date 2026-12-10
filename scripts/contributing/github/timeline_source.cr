require "json"
require "./issue"

module Contributing
  module Github
    # The issue or pull request that mentioned this one, in a
    # `cross-referenced` timeline event.
    struct TimelineSource
      include JSON::Serializable

      getter issue : Issue? = nil

      def initialize(@issue : Issue? = nil)
      end
    end
  end
end
