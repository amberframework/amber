require "json"

module Contributing::Github
  # Carries one login for GitHub's assignment and removal endpoints.
  struct AssigneeRequest
    include JSON::Serializable

    @[JSON::Field(key: "assignees")]
    getter list_of_assignees : Array(String)

    # Serializes the caller's login as a one-element list.
    def initialize(login : String)
      @list_of_assignees = [login]
    end
  end
end
