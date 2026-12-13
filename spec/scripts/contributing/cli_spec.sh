#!/usr/bin/env bash
set -euo pipefail
program="$RUNNER_TEMP/contributor_process"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/contributor-cli.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export GITHUB_EVENT_PATH="$scratch/event.json" GITHUB_REPOSITORY=example/caller
export CONTRIBUTOR_POLICY="$scratch" CONTRIBUTOR_REVIEW_GATES=description GITHUB_TOKEN=fixture
echo '{"issue":{"number":17,"created_at":"2026-12-08T00:00:00Z","updated_at":"2026-12-08T00:00:00Z"}}' > "$GITHUB_EVENT_PATH"
for number in 1 4294967295; do
  if "$program" check-gates --dry-run --pull-request "$number" > "$scratch/out" 2>&1; then exit 1; fi
  grep -Fxq "Checking pull request #$number." "$scratch/out"
  grep -Fq 'Missing contributor policy file: .github/pull_request_template.md' "$scratch/out"
done

# The missing template makes an unintended fallback fail with a different
# diagnostic before any network call. Only omission should reach that path.
if "$program" check-gates --dry-run > "$scratch/out" 2>&1; then exit 1; fi
grep -Fxq 'Checking pull request #17.' "$scratch/out"
grep -Fq 'Missing contributor policy file: .github/pull_request_template.md' "$scratch/out"
for number in 0 -1 4294967296 '' typo; do
  if "$program" check-gates --dry-run --pull-request "$number" > "$scratch/out" 2>&1; then exit 1; fi
  grep -Fx 'Expected a pull request number from 1 to 4294967295.' "$scratch/out" ||
    { cat "$scratch/out"; exit 1; }
done
echo "CLI number and fallback checks passed"

# Keep the policy directory empty. Any invocation of the writer on a quoted
# command would reach the missing-template refusal instead of this no-op.
cp "$GITHUB_EVENT_PATH" "$scratch/source"
for example in '> /recheck' 'How do I /recheck this?' $'~~~\n/recheck\n~~~' $'````\n```\n/recheck\n````' 'approved' '> pre-review result'; do
  jq --arg body "$example" '.issue.pull_request = {} |
    .comment = {id:1,body:$body,user:{login:"alice"},created_at:.issue.created_at}' "$scratch/source" > "$GITHUB_EVENT_PATH"
  : > "$scratch/output"
  GITHUB_OUTPUT="$scratch/output" "$program" check-gates > "$scratch/out" 2>&1
  grep -Fxq 'No actionable pull request command or review marker.' "$scratch/out"
  test ! -s "$scratch/output"
  if "$program" check-gates --dry-run --pull-request 1 > "$scratch/out" 2>&1; then exit 1; fi
  grep -Fxq 'Checking pull request #1.' "$scratch/out"
  grep -Fq 'Missing contributor policy file: .github/pull_request_template.md' "$scratch/out"
done
for command in '/recheck' 'pre-review result' 'Approved: 0123456789abcdef0123456789abcdef01234567'; do
  jq --arg body "$command" '.issue.pull_request = {} |
    .comment = {id:1,body:$body,user:{login:"alice"},created_at:.issue.created_at}' "$scratch/source" > "$GITHUB_EVENT_PATH"
  if GITHUB_OUTPUT="$scratch/output" "$program" check-gates --dry-run > "$scratch/out" 2>&1; then exit 1; fi
  grep -Fxq 'Checking pull request #17.' "$scratch/out"
  grep -Fq 'Missing contributor policy file: .github/pull_request_template.md' "$scratch/out"
  test ! -s "$scratch/output"
done
echo "PR comment routing passed"
for verdict in READY 'NOT READY'; do
  report=$(printf '```text\npre-review result\nRules version: 8\nHead: %s\nVerdict: %s\n```' '0123456789abcdef0123456789abcdef01234567' "$verdict")
  jq --arg body "$report" '.issue.pull_request = {} |
    .comment = {id:1,body:$body,user:{login:"alice"},created_at:.issue.created_at}' "$scratch/source" > "$GITHUB_EVENT_PATH"
  if "$program" check-gates --dry-run > "$scratch/out" 2>&1; then exit 1; fi
  grep -Fxq 'Checking pull request #17.' "$scratch/out"
  grep -Fq 'Missing contributor policy file: .github/pull_request_template.md' "$scratch/out"
done
echo "Fenced pre-review routing passed"

for previous in 'Approved: 0123456789abcdef0123456789abcdef01234567' "$report"; do
  for replacement in '' 'Withdrawn' "> $previous"; do
    jq --arg old "$previous" --arg body "$replacement" '.action = "edited" |
      .changes.body.from = $old | .issue.pull_request = {} |
      .comment = {id:1,body:$body,user:{login:"alice"},created_at:.issue.created_at}' "$scratch/source" > "$GITHUB_EVENT_PATH"
    if "$program" check-gates --dry-run > "$scratch/out" 2>&1; then exit 1; fi
    grep -Fxq 'Checking pull request #17.' "$scratch/out"
    grep -Fq 'Missing contributor policy file: .github/pull_request_template.md' "$scratch/out"
  done
  jq --arg body "$previous" '.action = "deleted" | .issue.pull_request = {} |
    .comment = {id:1,body:$body,user:{login:"alice"},created_at:.issue.created_at}' "$scratch/source" > "$GITHUB_EVENT_PATH"
  if "$program" check-gates --dry-run > "$scratch/out" 2>&1; then exit 1; fi
  grep -Fxq 'Checking pull request #17.' "$scratch/out"
done
for previous in '> pre-review result' 'Someone approved that.' 'How do I /recheck this?' ''; do
  jq --arg old "$previous" '.action = "edited" | .changes.body.from = $old |
    .issue.pull_request = {} | .comment = {id:1,body:"> /recheck",user:{login:"alice"},created_at:.issue.created_at}' "$scratch/source" > "$GITHUB_EVENT_PATH"
  "$program" check-gates --dry-run > "$scratch/out"
  grep -Fxq 'No actionable pull request command or review marker.' "$scratch/out"
done
echo "Edited and deleted review routing passed"

# The missing policy file is the first step after target validation.
printf '%s\n' '{"pull_request":{"number":17,"head":{"ref":"topic","sha":"abc"},"base":{"ref":"main","sha":"def"}}}' > "$GITHUB_EVENT_PATH"
for target in 16 18; do
  if "$program" check-gates --dry-run --pull-request "$target" --record-to "$scratch/record" > "$scratch/out" 2>&1; then exit 1; fi
  grep -Fxq 'The selected pull request must match the pull_request event.' "$scratch/out"
  if grep -Fq 'Checking pull request' "$scratch/out"; then exit 1; fi
  test ! -e "$scratch/record"
done
if "$program" check-gates --dry-run --pull-request 17 --record-to "$scratch/record" > "$scratch/out" 2>&1; then exit 1; fi
grep -Fxq 'Checking pull request #17.' "$scratch/out"
grep -Fq 'Missing contributor policy file: .github/pull_request_template.md' "$scratch/out"
printf '%s\n' '{}' > "$GITHUB_EVENT_PATH"
if "$program" check-gates --dry-run --pull-request 17 --record-to "$scratch/record" > "$scratch/out" 2>&1; then exit 1; fi
grep -Fxq -- '--record-to needs a pull_request event' "$scratch/out"
test ! -e "$scratch/record"
echo "CLI target consistency passed"
