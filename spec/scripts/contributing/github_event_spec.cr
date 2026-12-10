require "spec"
require "../../../scripts/contributing/github/commit_comparison"
require "../../../scripts/contributing/github/event"
require "../../../scripts/contributing/github/timeline_event"

# Trimmed from real webhook payloads: unknown keys stay in, because the
# reader must skip them.
private def issue_comment_payload : String
  <<-JSON
  {
    "action": "created",
    "issue": {
      "url": "https://api.github.com/repos/amberframework/amber/issues/12",
      "number": 12,
      "title": "A bug",
      "state": "open",
      "body": null,
      "user": {"login": "reporter", "id": 1, "type": "User"},
      "labels": [{"id": 5, "name": "claimed", "color": "ededed"}],
      "assignees": [{"login": "holder", "id": 2, "type": "User"}],
      "author_association": "NONE",
      "created_at": "2026-12-01T10:00:00Z",
      "updated_at": "2026-12-08T09:30:00Z"
    },
    "comment": {
      "id": 4400000001,
      "body": "/claim",
      "user": {"login": "contributor", "id": 3, "type": "User"},
      "author_association": "FIRST_TIME_CONTRIBUTOR",
      "created_at": "2026-12-08T09:30:00Z",
      "updated_at": "2026-12-08T09:30:00Z"
    },
    "repository": {"full_name": "amberframework/amber"},
    "sender": {"login": "contributor"}
  }
  JSON
end

private def pull_request_target_payload : String
  <<-JSON
  {
    "action": "opened",
    "number": 99,
    "pull_request": {
      "number": 99,
      "title": "Fix it",
      "body": "## Issue\\nCloses #12.",
      "state": "open",
      "draft": true,
      "user": {"login": "newcomer", "type": "User"},
      "head": {"ref": "fix/12-a-fix", "sha": "#{"a" * 40}", "repo": {"full_name": "newcomer/amber"}},
      "base": {"ref": "v2-dev", "sha": "#{"c" * 40}"},
      "author_association": "FIRST_TIME_CONTRIBUTOR"
    }
  }
  JSON
end

describe Contributing::Github::Event do
  it "reads an issue_comment payload" do
    event = Contributing::Github::Event.from_json(issue_comment_payload)
    issue = event.issue.should_not be_nil
    comment = event.comment.should_not be_nil
    issue.number.should eq 12
    issue.thread_of_a_pull_request?.should be_false
    issue.assigned_to?("holder").should be_true
    issue.has_label?("claimed").should be_true
    comment.id.should eq 4400000001_i64
    comment.body.should eq "/claim"
    comment.author_association.should eq "FIRST_TIME_CONTRIBUTOR"
  end

  it "reads a pull_request_target payload" do
    event = Contributing::Github::Event.from_json(pull_request_target_payload)
    pull_request = event.pull_request.should_not be_nil
    pull_request.head.sha.should eq "a" * 40
    pull_request.base.ref.should eq "v2-dev"
    pull_request.draft.should be_true
    pull_request.from_a_first_time_contributor?.should be_true
    pull_request.description.should eq "## Issue\nCloses #12."
  end

  it "reads a schedule payload, which carries no issue" do
    event = Contributing::Github::Event.from_json(%({"schedule": "17 9 * * *"}))
    event.issue.should be_nil
    event.pull_request.should be_nil
  end
end

describe Contributing::Github::TimelineEvent do
  it "reads a cross-reference from the holder's pull request" do
    json = <<-JSON
    {"event": "cross-referenced", "created_at": "2026-12-02T00:00:00Z",
     "source": {"type": "issue", "issue": {"number": 50, "title": "Fix", "state": "open",
       "user": {"login": "holder", "type": "User"}, "pull_request": {"html_url": "https://github.com/amberframework/amber/pull/50"},
       "created_at": "2026-12-02T00:00:00Z", "updated_at": "2026-12-07T00:00:00Z"}}}
    JSON
    event = Contributing::Github::TimelineEvent.from_json(json)
    mentioning_pull_request = event.mentioning_pull_request?.should_not be_nil
    mentioning_pull_request.user.login.should eq "holder"
  end

  it "reads a commit event, which has no created_at" do
    event = Contributing::Github::TimelineEvent.from_json(%({"event": "committed", "sha": "abc"}))
    event.created_at.should be_nil
    event.mentioning_pull_request?.should be_nil
  end
end

describe Contributing::Github::Comment do
  it "reads a comment whose account was deleted" do
    comment = Contributing::Github::Comment.from_json(%({"id": 1, "body": null, "user": null, "created_at": "2026-12-08T00:00:00Z"}))
    comment.user.login.should eq "deleted account"
    comment.body.should eq ""
  end
end

describe Contributing::Github::CommitComparison do
  it "reads the files of a comparison, with a renamed file's old path" do
    json = %({"status": "ahead", "files": [{"filename": "b.cr", "previous_filename": "a.cr", "status": "renamed"}]})
    Contributing::Github::CommitComparison.from_json(json).list_of_paths.should eq ["b.cr", "a.cr"]
  end

  it "raises on an answer with no file list, so the gates stay pending" do
    expect_raises(JSON::SerializableError, "files") do
      Contributing::Github::CommitComparison.from_json(%({"status": "ahead"}))
    end
  end
end

describe Contributing::Github::WorkflowRun do
  it "reads a workflow_run payload for a pull request from a fork, which GitHub links to no pull request" do
    json = <<-JSON
    {"action": "completed", "workflow_run": {"id": 48600000001, "name": "Contributor process (pull request)",
      "event": "pull_request", "status": "completed", "conclusion": "success",
      "path": ".github/workflows/contributor-process-pull-request.yml",
      "head_branch": "fix/12-a-fix", "head_sha": "#{"a" * 40}", "pull_requests": [],
      "head_repository": {"id": 1, "full_name": "newcomer/amber"}, "repository": {"full_name": "amberframework/amber"}}}
    JSON
    run = Contributing::Github::Event.from_json(json).workflow_run.should_not be_nil
    run.id.should eq 48600000001_i64
    run.event.should eq "pull_request"
    run.head_sha.should eq "a" * 40
    run.head_branch.should eq "fix/12-a-fix"
    run.head_repository.try(&.full_name).should eq "newcomer/amber"
    run.pull_requests.should be_empty
  end

  it "reads the pull requests GitHub links to a run from the same repository, whose repo has no full_name" do
    json = %({"id": 1, "event": "pull_request", "head_sha": "#{"a" * 40}", "pull_requests": [{"id": 9, "number": 1852,
      "head": {"ref": "fix/x", "sha": "#{"a" * 40}", "repo": {"id": 1, "url": "https://api.github.com/repos/amberframework/amber", "name": "amber"}},
      "base": {"ref": "v2-dev", "sha": "#{"c" * 40}"}}]})
    run = Contributing::Github::WorkflowRun.from_json(json)
    run.pull_requests.map(&.number).should eq [1852]
    run.pull_requests.first.head.repo.try(&.full_name).should eq ""
  end
end
