require "spec"
require "../../support/contributing/fake_github_connection"
require "../../../scripts/contributing/check_recorded_results_belong_to_run"

# The run GitHub reports, and the pull request it ran for: #1852 from the
# fork newcomer/amber, branch fix/12-a-fix, at head aaaa...
private RUN_HEAD_SHA     = "a" * 40
private PULL_REQUEST     = 1852_u32
private FORK_REPOSITORY  = "newcomer/amber"
private FORK_BRANCH      = "fix/12-a-fix"
private DESCRIPTION_SIZE = Contributing::GateResult::STATUS_DESCRIPTION_LIMIT

private def workflow_run(event : String = "pull_request", head_sha : String = RUN_HEAD_SHA, list_of_linked_numbers : Array(UInt32) = [] of UInt32) : Contributing::Github::WorkflowRun
  Contributing::Github::WorkflowRun.new(
    id: 7_i64,
    event: event,
    head_sha: head_sha,
    path: ".github/workflows/contributor-process-pull-request.yml",
    conclusion: "success",
    head_branch: FORK_BRANCH,
    head_repository: Contributing::Github::Repository.new(FORK_REPOSITORY),
    pull_requests: list_of_linked_numbers.map do |number|
      Contributing::Github::WorkflowRun::LinkedPullRequest.new(number, Contributing::Github::CommitRef.new(FORK_BRANCH, head_sha))
    end,
  )
end

private def connection_with_pull_request(head_repository : String? = FORK_REPOSITORY, head_branch : String = FORK_BRANCH) : ContributingSpec::FakeGithubConnection
  connection = ContributingSpec::FakeGithubConnection.new
  repo = head_repository ? Contributing::Github::Repository.new(head_repository) : nil
  connection.pull_requests_by_number[PULL_REQUEST] = Contributing::Github::PullRequest.new(
    number: PULL_REQUEST,
    user: Contributing::Github::User.new("newcomer"),
    head: Contributing::Github::CommitRef.new(head_branch, RUN_HEAD_SHA, repo),
    base: Contributing::Github::CommitRef.new("v2-dev", "c" * 40),
  )
  connection
end

private def five_statuses(description : String = "Every section is filled in.") : Array(Contributing::RecordedGateResults::RecordedStatus)
  Contributing::CheckPullRequestGates::LIST_OF_CONTEXTS.map do |context|
    Contributing::RecordedGateResults::RecordedStatus.new(context, "success", description)
  end.to_a
end

private def recorded_text(
  pull_request_number : UInt32 = PULL_REQUEST,
  head_sha : String = RUN_HEAD_SHA,
  event_action : String = "opened",
  statuses : Array(Contributing::RecordedGateResults::RecordedStatus) = five_statuses,
) : String
  Contributing::RecordedGateResults.new(pull_request_number, head_sha, event_action, statuses).to_json
end

private def check(text : String, run : Contributing::Github::WorkflowRun = workflow_run, connection : ContributingSpec::FakeGithubConnection = connection_with_pull_request) : Contributing::CheckRecordedResultsBelongToRun
  Contributing::CheckRecordedResultsBelongToRun.new(text, run, "amberframework/amber", connection)
end

private def refusal_of(text : String, run : Contributing::Github::WorkflowRun = workflow_run, connection : ContributingSpec::FakeGithubConnection = connection_with_pull_request) : String
  error = expect_raises(Contributing::RecordedResultsRefused) { check(text, run, connection).perform }
  error.message || ""
end

describe Contributing::CheckRecordedResultsBelongToRun do
  it "accepts a record that matches the run, and returns it with the pull request read" do
    checker = check(recorded_text)
    recorded = checker.perform
    recorded.pull_request_number.should eq PULL_REQUEST
    recorded.head_sha.should eq RUN_HEAD_SHA
    recorded.statuses.map(&.context).should eq Contributing::CheckPullRequestGates::LIST_OF_CONTEXTS.to_a
    checker.pull_request.try(&.number).should eq PULL_REQUEST
  end

  it "accepts a record for a pull request GitHub links to the run, from the same repository" do
    check(recorded_text, workflow_run(list_of_linked_numbers: [PULL_REQUEST])).perform.pull_request_number.should eq PULL_REQUEST
  end

  it "accepts a record with no statuses, written when the pull request was not judged" do
    check(recorded_text(statuses: [] of Contributing::RecordedGateResults::RecordedStatus)).perform.statuses.should be_empty
  end

  it "refuses a record whose head SHA is not the run's" do
    refusal_of(recorded_text(head_sha: "b" * 40)).should eq "Refused the recorded results of run 7: the recorded head #{"b" * 40} is not the run's head #{RUN_HEAD_SHA}."
  end

  it "refuses an unknown status name" do
    statuses = five_statuses[0, 4] + [Contributing::RecordedGateResults::RecordedStatus.new("ci/green", "success", "Looks fine.")]
    refusal_of(recorded_text(statuses: statuses)).should eq "Refused the recorded results of run 7: the recorded status name is not one of the five contributor-process statuses."
  end

  it "accepts a description of exactly #{DESCRIPTION_SIZE} characters" do
    check(recorded_text(statuses: five_statuses("d" * DESCRIPTION_SIZE))).perform.statuses.first.description.size.should eq DESCRIPTION_SIZE
  end

  it "refuses a description one character over #{DESCRIPTION_SIZE}" do
    refusal_of(recorded_text(statuses: five_statuses("d" * (DESCRIPTION_SIZE + 1)))).should eq(
      "Refused the recorded results of run 7: the description of contributor-process/description is #{DESCRIPTION_SIZE + 1} characters; at most #{DESCRIPTION_SIZE} are allowed.")
  end

  it "refuses a description holding a control character, such as a newline" do
    refusal_of(recorded_text(statuses: five_statuses("one\ntwo"))).should eq "Refused the recorded results of run 7: the description of contributor-process/description holds a control character."
  end

  it "refuses a state outside pending, success and failure" do
    statuses = [Contributing::RecordedGateResults::RecordedStatus.new(Contributing::CheckPullRequestGates::LIST_OF_CONTEXTS.first, "error", "x")]
    refusal_of(recorded_text(statuses: statuses)).should eq "Refused the recorded results of run 7: the state of contributor-process/description is not one of pending, success, failure."
  end

  it "refuses a status recorded twice, so six statuses never pass" do
    statuses = five_statuses + [five_statuses.first]
    refusal_of(recorded_text(statuses: statuses)).should eq "Refused the recorded results of run 7: a status is recorded twice."
  end

  it "accepts a record of exactly #{Contributing::CheckRecordedResultsBelongToRun::MAXIMUM_RECORDED_BYTES} bytes" do
    text = recorded_text
    padded = text.rchop("}") + " " * (Contributing::CheckRecordedResultsBelongToRun::MAXIMUM_RECORDED_BYTES - text.bytesize) + "}"
    padded.bytesize.should eq Contributing::CheckRecordedResultsBelongToRun::MAXIMUM_RECORDED_BYTES
    check(padded).perform.pull_request_number.should eq PULL_REQUEST
  end

  it "refuses a record one byte over #{Contributing::CheckRecordedResultsBelongToRun::MAXIMUM_RECORDED_BYTES}" do
    text = recorded_text
    padded = text.rchop("}") + " " * (Contributing::CheckRecordedResultsBelongToRun::MAXIMUM_RECORDED_BYTES + 1 - text.bytesize) + "}"
    refusal_of(padded).should eq "Refused the recorded results of run 7: the recorded results are 4097 bytes; at most 4096 are read."
  end

  it "refuses a key the record does not have" do
    text = recorded_text.rchop("}") + %(,"target_url":"https://example.com"})
    # The parser reports the column where the unknown key's string starts.
    key_column = text.index!(%("target_url")) + 1
    refusal_of(text).should eq "Refused the recorded results of run 7: the recorded results are not the expected JSON: " \
                               "Unknown JSON attribute: target_url\n  parsing Contributing::RecordedGateResults#target_url " \
                               "at line 1, column #{key_column}."
  end

  it "refuses an empty record, as when the artifact holds no results.json" do
    refusal_of("").should eq "Refused the recorded results of run 7: the recorded results are empty."
  end

  it "refuses text that is not JSON" do
    refusal_of("not json").should eq "Refused the recorded results of run 7: the recorded results are not the expected JSON: " \
                                     "Unexpected char 'o' at line 1, column 2."
  end

  it "accepts pull request number 1 and refuses 0" do
    connection = connection_with_pull_request
    connection.pull_requests_by_number[1_u32] = connection.pull_requests_by_number[PULL_REQUEST]
    check(recorded_text(pull_request_number: 1), connection: connection).perform.pull_request_number.should eq 1
    refusal_of(recorded_text(pull_request_number: 0)).should eq "Refused the recorded results of run 7: pull request number 0 is not positive."
  end

  it "accepts the largest UInt32 pull request number and refuses one more before reading GitHub" do
    connection = connection_with_pull_request
    maximum = 4_294_967_295_u32
    connection.pull_requests_by_number[maximum] = connection.pull_requests_by_number[PULL_REQUEST]
    record = recorded_text(pull_request_number: maximum)
    check(record, connection: connection).perform.pull_request_number.should eq maximum
    connection.list_of_pull_requests_read.should eq [maximum]
    connection.list_of_pull_requests_read.clear
    refusal_of(record.sub("4294967295", "4294967296"), connection: connection).should eq "Refused the recorded results of run 7: pull_request_number must be an unsigned integer from 1 to 4294967295."
    connection.list_of_pull_requests_read.should be_empty
  end

  it "refuses a head that is not a full lowercase commit SHA" do
    refusal_of(recorded_text(head_sha: "A" * 40)).should eq "Refused the recorded results of run 7: the recorded head is not a full commit SHA."
  end

  it "refuses an event action the recording workflow does not run on" do
    refusal_of(recorded_text(event_action: "closed")).should eq "Refused the recorded results of run 7: the recorded event action is not one of opened, edited, synchronize, reopened, ready_for_review."
  end

  it "refuses a run started by any event other than pull_request" do
    refusal_of(recorded_text, workflow_run(event: "push")).should eq "Refused the recorded results of run 7: the run's event is push, not pull_request."
  end

  it "refuses a pull request GitHub does not link to the run when it links others" do
    refusal_of(recorded_text, workflow_run(list_of_linked_numbers: [1700_u32])).should eq "Refused the recorded results of run 7: pull request #1852 is not among the pull requests GitHub links to the run."
  end

  it "refuses a pull request whose head is in another repository than the run's" do
    refusal_of(recorded_text, connection: connection_with_pull_request(head_repository: "someone-else/amber")).should eq(
      "Refused the recorded results of run 7: pull request #1852's head repository is not the run's.")
  end

  it "refuses a pull request whose head repository was deleted" do
    refusal_of(recorded_text, connection: connection_with_pull_request(head_repository: nil)).should eq(
      "Refused the recorded results of run 7: pull request #1852's head repository is not the run's.")
  end

  it "refuses a pull request whose head branch is not the run's" do
    refusal_of(recorded_text, connection: connection_with_pull_request(head_branch: "other")).should eq(
      "Refused the recorded results of run 7: pull request #1852's head branch is not the run's.")
  end

  it "refuses a pull request number that does not exist" do
    refusal_of(recorded_text(pull_request_number: 99)).should eq "Refused the recorded results of run 7: pull request #99 does not exist in amberframework/amber."
  end
end
