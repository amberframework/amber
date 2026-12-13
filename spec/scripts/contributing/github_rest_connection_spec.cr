require "spec"
require "../../support/contributing/assignment_connection"
require "../../../scripts/contributing/respond_to_issue_comment"
require "../../../scripts/contributing/github_rest_connection"

describe Contributing::GithubRestConnection do
  describe "#record_allowance" do
    it "replaces the allowance after each response including a header with different capitalization" do
      connection = Contributing::GithubRestConnection.new("example/caller", "fixture")
      connection.remaining_requests.should eq 0_u32
      connection.record_allowance(HTTP::Headers{"X-RateLimit-Remaining" => "35"})
      connection.remaining_requests.should eq 35_u32
      connection.record_allowance(HTTP::Headers{"x-ratelimit-remaining" => "34"})
      connection.remaining_requests.should eq 34_u32
    end

    context "at the boundary: an unsigned remaining count" do
      it "accepts zero and the UInt32 maximum" do
        connection = Contributing::GithubRestConnection.new("example/caller", "fixture")
        connection.record_allowance(HTTP::Headers{"X-RateLimit-Remaining" => "4294967295"})
        connection.remaining_requests.should eq 4_294_967_295_u32
        connection.record_allowance(HTTP::Headers{"X-RateLimit-Remaining" => "0"})
        connection.remaining_requests.should eq 0_u32
      end
    end

    context "just past the boundary: an invalid count" do
      it "resets the previous allowance for an absent, empty, malformed, negative or oversized header" do
        connection = Contributing::GithubRestConnection.new("example/caller", "fixture")
        ["", "many", "-1", "4294967296"].each do |invalid|
          connection.record_allowance(HTTP::Headers{"X-RateLimit-Remaining" => "35"})
          connection.remaining_requests.should eq 35_u32
          connection.record_allowance(HTTP::Headers{"X-RateLimit-Remaining" => invalid})
          connection.remaining_requests.should eq 0_u32
          (connection.remaining_requests >= 35_u32).should be_false
        end
        connection.record_allowance(HTTP::Headers{"X-RateLimit-Remaining" => "35"})
        connection.record_allowance(HTTP::Headers.new)
        connection.remaining_requests.should eq 0_u32
      end
    end
  end
end

describe Contributing::Github::AssigneeRequest do
  it "encodes the GitHub assignees array for assignment and removal" do
    request = Contributing::Github::AssigneeRequest.new("caller-lead")
    request.to_json.should eq %({"assignees":["caller-lead"]})
  end
end

private def release_response(connection : ContributingSpec::AssignmentConnection) : Nil
  Contributing::ReleaseIssueForCommenter.new(12, "holder", false, connection, IO::Memory.new).perform
end

private def held_issue_response : String
  %({"number":12,"created_at":"2026-12-08T00:00:00Z","updated_at":"2026-12-08T00:00:00Z","assignees":[{"login":"holder"}],"labels":[{"name":"claimed"}]})
end

describe "assignment response confirmation" do
  it "retires the label only after an explicit empty list" do
    connection = ContributingSpec::AssignmentConnection.new([held_issue_response, %({"assignees":[]}), "[]", "{}"])
    release_response(connection)
    connection.list_of_requests.should eq [
      "GET /repos/example/caller/issues/12",
      "DELETE /repos/example/caller/issues/12/assignees",
      "DELETE /repos/example/caller/issues/12/labels/claimed",
      "POST /repos/example/caller/issues/12/comments",
    ]
  end

  it "confirms a missing deletion response with a GET and preserves the remaining holder" do
    connection = ContributingSpec::AssignmentConnection.new([held_issue_response, "{}", %({"assignees":[{"login":"other"}]}), "{}"])
    release_response(connection)
    connection.list_of_requests.should eq [
      "GET /repos/example/caller/issues/12",
      "DELETE /repos/example/caller/issues/12/assignees",
      "GET /repos/example/caller/issues/12",
      "POST /repos/example/caller/issues/12/comments",
    ]
  end

  it "preserves the label and reports an ignored removal" do
    connection = ContributingSpec::AssignmentConnection.new([held_issue_response, held_issue_response])
    expect_raises(Contributing::CheckError, "GitHub still lists @holder on #12.") { release_response(connection) }
    connection.list_of_requests.size.should eq 2
  end

  it "preserves the label and the recovery signal when deletion and confirmation omit assignments" do
    connection = ContributingSpec::AssignmentConnection.new([held_issue_response, "{}", "{}"])
    comment = Contributing::Github::Comment.new(1_i64, Contributing::Github::User.new("holder"), Time.utc, "/release")
    dispatcher = Contributing::RespondToIssueComment.new(12, false, comment, Contributing::ListedMaintainers.new(""), connection, IO::Memory.new)
    File.tempfile("confirmation-output") do |file|
      expect_raises(JSON::SerializableError, "Missing JSON attribute: assignees") { dispatcher.perform_and_record(file.path) }
      File.read(file.path).should eq "claim_changed=true\n"
    ensure
      file.delete
    end
    connection.list_of_requests.should eq [
      "GET /repos/example/caller/issues/12",
      "DELETE /repos/example/caller/issues/12/assignees",
      "GET /repos/example/caller/issues/12",
    ]
  end

  it "refuses null assignments on both reads before claiming a successful release" do
    connection = ContributingSpec::AssignmentConnection.new([held_issue_response, %({"assignees":null}), %({"assignees":null})])
    error = expect_raises(JSON::SerializableError, "assignees") { release_response(connection) }
    error.attribute.should eq "assignees"
    connection.list_of_requests.size.should eq 3
  end
end

describe "issue with unreported assignment state" do
  it "allows thread identification but refuses to infer an available issue" do
    issue = Contributing::Github::Issue.from_json(%({"number":12,"created_at":"2026-12-08T00:00:00Z","updated_at":"2026-12-08T00:00:00Z"}))
    issue.number.should eq 12_u32
    expect_raises(Contributing::CheckError, "GitHub omitted the assignees for #12.") { issue.list_of_assignee_logins }
  end
end

private def available_issue_response : String
  %({"number":12,"created_at":"2026-12-08T00:00:00Z","updated_at":"2026-12-08T00:00:00Z","assignees":[],"labels":[]})
end

private def claim_dispatcher(connection : ContributingSpec::AssignmentConnection) : Contributing::RespondToIssueComment
  comment = Contributing::Github::Comment.new(1_i64, Contributing::Github::User.new("holder"), Time.utc, "/claim")
  Contributing::RespondToIssueComment.new(12, false, comment, Contributing::ListedMaintainers.new(""), connection, IO::Memory.new)
end

describe "claim assignment confirmation" do
  it "labels a confirmed holder exactly once and makes the claim visible to the sweep" do
    assigned = %({"assignees":[{"login":"holder"}]})
    [assigned, "{}", %({"assignees":null}), "lost response"].each do |response|
      replies = [available_issue_response, response]
      expected = ["GET /repos/example/caller/issues/12", "POST /repos/example/caller/issues/12/assignees"]
      unless response == assigned
        replies << assigned
        expected << "GET /repos/example/caller/issues/12"
      end
      replies << "[]" << "{}" << "[#{held_issue_response}]"
      connection = ContributingSpec::AssignmentConnection.new(replies)
      connection.list_of_label_writes.should be_empty
      File.tempfile("claim-output") do |file|
        claim_dispatcher(connection).perform_and_record(file.path)
        File.read(file.path).should eq "claim_changed=true\n"
      ensure
        file.delete
      end
      expected << "POST /repos/example/caller/issues/12/labels" << "POST /repos/example/caller/issues/12/comments"
      connection.list_of_requests.should eq expected
      connection.list_of_label_writes.should eq [%({"labels":["claimed"]})]
      eligible = connection.list_of_open_issues_labeled("claimed")
      eligible.size.should eq 1
      eligible.first.list_of_assignee_logins.should eq ["holder"]
      eligible.first.has_label?("claimed").should be_true
      connection.list_of_requests.last.should contain "issues?state=open&labels=claimed&per_page="
    end
  end

  it "records a confirmed refusal without labeling or retrying the assignment" do
    [%({"assignees":[]}), %({"assignees":[{"login":"other"}]})].each do |confirmed|
      connection = ContributingSpec::AssignmentConnection.new([available_issue_response, "{}", confirmed, "{}"])
      File.tempfile("refusal-output") do |file|
        claim_dispatcher(connection).perform_and_record(file.path)
        File.read(file.path).should eq "claim_changed=false\n"
      ensure
        file.delete
      end
      connection.list_of_label_writes.should be_empty
      connection.list_of_requests.should eq [
        "GET /repos/example/caller/issues/12",
        "POST /repos/example/caller/issues/12/assignees",
        "GET /repos/example/caller/issues/12",
        "POST /repos/example/caller/issues/12/comments",
      ]
    end
  end

  it "surfaces an inconclusive readback and records the recovery handoff" do
    connection = ContributingSpec::AssignmentConnection.new([available_issue_response, "lost response", "{}"])
    File.tempfile("recovery-output") do |file|
      expect_raises(JSON::SerializableError, "Missing JSON attribute: assignees") { claim_dispatcher(connection).perform_and_record(file.path) }
      File.read(file.path).should eq "claim_changed=true\n"
    ensure
      file.delete
    end
    connection.list_of_label_writes.should be_empty
    connection.list_of_requests.should eq [
      "GET /repos/example/caller/issues/12",
      "POST /repos/example/caller/issues/12/assignees",
      "GET /repos/example/caller/issues/12",
    ]
  end
end

describe "inconclusive reservation release" do
  it "keeps the reservation without any write when confirmation omits assignees" do
    reserved = %({"number":12,"created_at":"2026-12-08T00:00:00Z","updated_at":"2026-12-08T00:00:00Z","assignees":[],"labels":[{"name":"in progress"}]})
    connection = ContributingSpec::AssignmentConnection.new([reserved, "{}"])
    policy = Contributing::RepositoryPolicy.new("main", "in progress", "none")
    action = Contributing::ReleaseIssueForCommenter.new(12, "lead", true, connection, IO::Memory.new, policy)
    expect_raises(JSON::SerializableError, "Missing JSON attribute: assignees") { action.perform }
    action.change_attempted?.should be_false
    connection.list_of_requests.should eq ["GET /repos/example/caller/issues/12", "GET /repos/example/caller/issues/12"]
  end
end
