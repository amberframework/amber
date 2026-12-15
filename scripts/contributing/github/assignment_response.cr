require "json"
require "./user"

module Contributing::Github
  # A mutation or readback must explicitly list every remaining assignee.
  # Missing or null data raises a JSON error instead of confirming a release.
  struct AssignmentResponse
    include JSON::Serializable

    @[JSON::Field(key: "assignees")]
    getter list_of_assignees : Array(User)

    # Returns the logins from a confirmed response, including an empty list.
    def list_of_logins : Array(String)
      list_of_assignees.map(&.login)
    end
  end
end
