#!/usr/bin/env bash
# Run from the repository with the checker built by the docs job.
set -euo pipefail
checker=$1
work=$(mktemp -d "${TMPDIR:-/tmp}/citations.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/head/spec"
printf 'first\nlast' > "$work/head/spec/example.cr"
body="$work/body.md"
expect() {
  local status=0
  "$checker" "${@:3}" > "$work/out" 2>&1 || status=$?
  if [[ $status != "$1" || $(cat "$work/out") != "$2" ]]; then
    echo "Expected $1 and '$2', got $status and:"
    cat "$work/out"
    exit 1
  fi
}
printf 'spec/example.cr:1,2\n' > "$body"
expect 0 '' --root "$work/head" "$body"
printf 'spec/example.cr:3\n' > "$body"
expect 1 "$body: spec/example.cr:3: the file has 2 lines" --root "$work/head" "$body"
printf 'spec/gone.cr:1\n' > "$body"
expect 1 "$body: spec/gone.cr:1: no such file at this commit" --root "$work/head" "$body"
printf 'No citations.\n' > "$body"
expect 0 '' --root "$work/head" "$body"
expect 0 '' "$body"
expect 2 'Usage: check_cited_lines [--root DIRECTORY] MARKDOWN_FILE...' --root
expect 2 'Usage: check_cited_lines [--root DIRECTORY] MARKDOWN_FILE...' --root "$work/head"
expect 2 "$work/missing: no such directory" --root "$work/missing" "$body"
expect 2 "$work/missing: no such file" --root "$work/head" "$work/missing"
echo "Citation CLI cases passed"

# Run the workflow's check step in a real Git tree, with the trusted binary
# outside it. Names and body text must reach the checker literally.
cp "$checker" "$work/check_cited_lines"
ruby -ryaml -e 'puts YAML.safe_load(File.read(ARGV[0])).fetch("jobs").fetch("citations-match-head").fetch("steps").last.fetch("run")' \
  .github/workflows/citations-match-head.yml > "$work/check.sh"
mkdir -p "$work/trusted/scripts/contributing/bin"
cp scripts/contributing/bin/check_cited_lines.cr "$work/trusted/scripts/contributing/bin/"
cd "$work"
work=$PWD
export RUNNER_TEMP="$work" GITHUB_EVENT_PATH="$work/event.json"
git init -q head
mkdir -p head/scripts/contributing/bin
printf 'invalid Crystal\n' > head/scripts/contributing/bin/check_cited_lines.cr
commit_head() {
  git -C head add .
  git -C head -c user.name=Fixture -c user.email=fixture@example.com commit -qm fixture
}
mkdir -p head/docs/nested
printf 'spec/gone.cr:1\n' > head/docs/removed.md
cp head/docs/removed.md head/docs/unchanged.md
commit_head
BASE_SHA=$(git -C head rev-parse HEAD)
export BASE_SHA
rm head/docs/removed.md
printf 'spec/example.cr:2\n' > 'head/docs/nested/two words.md'
commit_head
printf '%s\n' '{"pull_request":{"body":"$(touch ran) `touch ran` spec/example.cr:1"}}' > "$GITHUB_EVENT_PATH"
bash check.sh
test ! -e ran
test ! -e head/ran
printf '%s\n' '{"pull_request":{"body":"spec/example.cr:3"}}' > "$GITHUB_EVENT_PATH"
expect_workflow_failure() {
  local status=0
  bash check.sh > out 2>&1 || status=$?
  [[ $status == 1 ]] && grep -Fqx "$1" out || { cat out; exit 1; }
}
expect_workflow_failure "$work/body.md: spec/example.cr:3: the file has 2 lines"
printf '%s\n' '{"pull_request":{"body":null}}' > "$GITHUB_EVENT_PATH"
bash check.sh
printf 'spec/example.cr:3\n' > 'head/docs/nested/two words.md'
commit_head
expect_workflow_failure "$work/head/docs/nested/two words.md: spec/example.cr:3: the file has 2 lines"
git -C head mv 'docs/nested/two words.md' docs/moved.md
commit_head
expect_workflow_failure "$work/head/docs/moved.md: spec/example.cr:3: the file has 2 lines"
rm head/docs/moved.md
ln -s "$work/body.md" head/docs/link.md
commit_head
expect_workflow_failure 'docs/link.md: expected a regular Markdown file'
rm head/docs/link.md
ln -sf "$work/body.md" head/docs/unchanged.md
commit_head
expect_workflow_failure 'docs/unchanged.md: expected a regular Markdown file'
git -C head checkout -q "$BASE_SHA" -- docs/unchanged.md
git -C head mv docs/unchanged.md docs/renamed.md
commit_head
expect_workflow_failure "$work/head/docs/renamed.md: spec/gone.cr:1: no such file at this commit"
git -C head mv docs/renamed.md docs/unchanged.md

# The exact predecessor has no --root: it runs inside the head, and only when
# the head holds no link. The fixture's checker source stands in for it here,
# and a recorder in place of the binary shows how it is called.
predecessor=$(shasum -a 256 trusted/scripts/contributing/bin/check_cited_lines.cr | cut -d ' ' -f 1)
sed "s/^previous=.*/previous=$predecessor/" check.sh > check.previous.sh
mv check.previous.sh check.sh
printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\n" "$PWD" "$@" > "$RUNNER_TEMP/called"' > check_cited_lines
chmod +x check_cited_lines
printf 'spec/example.cr:1\n' > head/docs/page.md
commit_head
bash check.sh
printf '%s\n' "$work/head" "$work/body.md" "$work/head/docs/page.md" > called.expected
cmp called called.expected
rm called
ln -s ../spec/example.cr head/docs/example.cr
commit_head
expect_workflow_failure 'The previous checker cannot follow links safely.'
test ! -e called
echo "Citation workflow cases passed"
