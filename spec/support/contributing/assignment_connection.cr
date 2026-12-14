require "../../../scripts/contributing/github_rest_connection"

# Exercises production response decoding without a transport or credentials.
class ContributingSpec::AssignmentConnection < Contributing::GithubRestConnection
  getter list_of_requests = [] of String
  getter list_of_label_writes = [] of String

  def initialize(@list_of_responses : Array(String))
    super("example/caller", "fixture")
  end

  protected def request(method : String, path : String, body : String? = nil) : HTTP::Client::Response
    @list_of_requests << "#{method} #{path}"
    if method == "POST" && path == "/repos/example/caller/issues/12/labels"
      @list_of_label_writes << (body || "")
    end
    response = @list_of_responses.shift
    raise IO::Error.new("Lost assignment response") if response == "lost response"
    HTTP::Client::Response.new(200, response)
  end
end
