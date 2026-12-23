require "json"

module Contributing
  module Github
    # The `pull_request` object GitHub puts on an issue that is really a
    # pull request. Its presence is what matters; its URL is kept for messages.
    struct PullRequestLink
      include JSON::Serializable

      getter html_url : String = ""

      def initialize(@html_url : String = "")
      end
    end
  end
end
