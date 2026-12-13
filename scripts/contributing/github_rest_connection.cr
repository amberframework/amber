require "http/client"
require "json"
require "uri"
require "./github_connection"
require "./github/assignee_request"
require "./github/assignment_response"
require "./github_request_failed"

module Contributing
  # Reads and writes one repository through the GitHub REST API, with the
  # workflow's token.
  class GithubRestConnection < GithubConnection
    # A missing or malformed allowance prevents another refresh from starting.
    getter remaining_requests : UInt32 = 0_u32

    API_HOST    = "api.github.com"
    API_VERSION = "2022-11-28"
    PAGE_SIZE   = 100

    def initialize(@repository : String, @token : String)
    end

    def issue(number : UInt32) : Github::Issue
      Github::Issue.from_json(request("GET", "#{repository_path}/issues/#{number}").body)
    end

    def list_of_comments(number : UInt32) : Array(Github::Comment)
      list_of_comments = [] of Github::Comment
      each_page("#{repository_path}/issues/#{number}/comments") do |page|
        list_of_comments.concat(Array(Github::Comment).from_json(page))
      end
      list_of_comments
    end

    def list_of_timeline_events(number : UInt32) : Array(Github::TimelineEvent)
      list_of_events = [] of Github::TimelineEvent
      each_page("#{repository_path}/issues/#{number}/timeline") do |page|
        list_of_events.concat(Array(Github::TimelineEvent).from_json(page))
      end
      list_of_events
    end

    def list_of_open_issues_labeled(label_name : String) : Array(Github::Issue)
      list_of_issues = [] of Github::Issue
      each_page("#{repository_path}/issues?state=open&labels=#{URI.encode_www_form(label_name)}") do |page|
        list_of_issues.concat(Array(Github::Issue).from_json(page))
      end
      list_of_issues.reject(&.thread_of_a_pull_request?)
    end

    def pull_request(number : UInt32) : Github::PullRequest
      Github::PullRequest.from_json(request("GET", "#{repository_path}/pulls/#{number}").body)
    end

    def list_of_open_pull_requests_to(branch_name : String) : Array(Github::PullRequest)
      list_of_pull_requests = [] of Github::PullRequest
      each_page("#{repository_path}/pulls?state=open&base=#{URI.encode_www_form(branch_name)}") do |page|
        list_of_pull_requests.concat(Array(Github::PullRequest).from_json(page))
      end
      list_of_pull_requests
    end

    # The first page lists the files; `per_page=1` trims only the commits.
    def comparison_with_branch(branch_name : String, head_sha : String) : Github::CommitComparison
      Github::CommitComparison.from_json(request("GET", "#{repository_path}/compare/#{URI.encode_path_segment(branch_name)}...#{head_sha}?per_page=1").body)
    end

    def list_of_reviews(number : UInt32) : Array(Github::Review)
      list_of_reviews = [] of Github::Review
      each_page("#{repository_path}/pulls/#{number}/reviews") do |page|
        list_of_reviews.concat(Array(Github::Review).from_json(page))
      end
      list_of_reviews
    end

    def add_comment(number : UInt32, body : String) : Nil
      request("POST", "#{repository_path}/issues/#{number}/comments", {body: body}.to_json)
    end

    def add_assignee(number : UInt32, login : String) : Bool
      response_body = request("POST", "#{repository_path}/issues/#{number}/assignees", Github::AssigneeRequest.new(login).to_json).body
      Github::AssignmentResponse.from_json(response_body).list_of_logins.includes?(login)
    rescue GithubRequestFailed | JSON::ParseException | IO::Error
      # The POST may have succeeded. A confirmed holder still needs the
      # claim label for the daily sweep. Let a failed readback reach the
      # dispatcher with change_attempted set so it records the handoff.
      confirmed_assignee_logins(number).includes?(login)
    end

    # Uses the deletion response as the source of truth for label cleanup.
    def remove_assignee(number : UInt32, login : String) : Array(String)
      response = request("DELETE", "#{repository_path}/issues/#{number}/assignees", Github::AssigneeRequest.new(login).to_json)
      Github::AssignmentResponse.from_json(response.body).list_of_logins
    end

    # The confirmation GET is as strict as the original assignment or removal response.
    def confirmed_assignee_logins(number : UInt32) : Array(String)
      response = request("GET", "#{repository_path}/issues/#{number}")
      Github::AssignmentResponse.from_json(response.body).list_of_logins
    end

    # Replaces the previous allowance on every response, including errors.
    def record_allowance(headers : HTTP::Headers) : Nil
      allowance = headers["X-RateLimit-Remaining"]?
      @remaining_requests = allowance && allowance.to_u32? || 0_u32
    end

    def add_label(number : UInt32, label_name : String) : Nil
      request("POST", "#{repository_path}/issues/#{number}/labels", {labels: [label_name]}.to_json)
    end

    def remove_label(number : UInt32, label_name : String) : Nil
      request("DELETE", "#{repository_path}/issues/#{number}/labels/#{URI.encode_path_segment(label_name)}")
    rescue error : GithubRequestFailed
      raise error unless error.not_found?
    end

    def set_status(sha : String, result : GateResult, target_url : String) : Nil
      status = {
        state:       result.state.to_api_state,
        context:     result.context,
        description: result.status_description,
        target_url:  target_url,
      }
      request("POST", "#{repository_path}/statuses/#{sha}", status.to_json)
    end

    private def repository_path : String
      "/repos/#{@repository}"
    end

    # Yields the body of each page of a list, following GitHub's `Link`
    # header until there is no next page.
    private def each_page(path : String, & : String ->) : Nil
      separator = path.includes?('?') ? '&' : '?'
      next_path : String? = "#{path}#{separator}per_page=#{PAGE_SIZE}"
      while current_path = next_path
        response = request("GET", current_path)
        yield response.body
        next_path = next_page_path(response.headers["Link"]?)
      end
    end

    # Returns the path and query of the `rel="next"` link, or nil on the
    # last page. Only the path is kept, so every request stays on API_HOST.
    private def next_page_path(link_header : String?) : String?
      return unless link_header
      link_header.split(',').each do |link|
        target, _, relation = link.partition(';')
        next unless relation.includes?(%(rel="next"))
        return URI.parse(target.strip.lchop('<').rchop('>')).request_target
      end
      nil
    end

    # Performs one API request. A fixture can supply response bodies here.
    protected def request(method : String, path : String, body : String? = nil) : HTTP::Client::Response
      headers = HTTP::Headers{
        "Accept"               => "application/vnd.github+json",
        "Authorization"        => "Bearer #{@token}",
        "User-Agent"           => "amberframework-contributor-process",
        "X-GitHub-Api-Version" => API_VERSION,
      }
      headers["Content-Type"] = "application/json" if body
      client = HTTP::Client.new(API_HOST, tls: true)
      response = begin
        client.exec(method, path, headers: headers, body: body)
      ensure
        client.close
      end
      record_allowance(response.headers)
      return response if response.success?
      raise GithubRequestFailed.new(response.status_code, "#{method} #{path} answered #{response.status_code}: #{response.body[0, 300]}")
    end
  end
end
