require "json"

module Contributing
  module Github
    # A repository as the REST API and webhook payloads name it. The
    # `repo` object inside a workflow run's pull request list has no
    # `full_name`, so it reads as an empty string there.
    struct Repository
      include JSON::Serializable

      getter full_name : String = ""

      def initialize(@full_name : String = "")
      end
    end
  end
end
