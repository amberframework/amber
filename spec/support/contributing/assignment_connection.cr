require "../../../scripts/contributing/github_rest_connection"

# Exercises production response decoding without a transport or credentials.
class ContributingSpec::AssignmentConnection < Contributing::GithubRestConnection
  getter list_of_requests = [] of String

  def initialize(@list_of_responses : Array(String))
    super("example/caller", "fixture")
  end

  protected def request(method : String, path : String, body : String? = nil) : HTTP::Client::Response
    @list_of_requests << "#{method} #{path}"
    HTTP::Client::Response.new(200, @list_of_responses.shift)
  end
end
