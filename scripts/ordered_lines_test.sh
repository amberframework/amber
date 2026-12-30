#!/usr/bin/env bash
# Boundary cases for require_ordered_lines (scripts/ordered_lines.sh).
set -euo pipefail

. "$(dirname "$0")/ordered_lines.sh"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0

# The lines the matcher looks for.
wanted_lines=('one &&' 'two &&' 'three &&' 'four')

# expect NAME STATUS MESSAGE: runs the matcher on $work/doc.md with
# wanted_lines and checks its exit status and its exact diagnostic.
expect() {
  local name="$1" want_status="$2" want_message="$3" status=0 message
  message="$( (require_ordered_lines "$work/doc.md" "${wanted_lines[@]}") 2>&1 )" || status=$?
  if [ "$status" != "$want_status" ] || [ "$message" != "$want_message" ]; then
    echo "FAIL $name: status $status, message: $message" >&2
    failures=$((failures + 1))
  else
    echo "ok $name"
  fi
}
fail_message() {
  echo "$work/doc.md does not have the required lines as one unbroken, ordered run; expected next: $1"
}

printf 'intro\none &&\n  two &&\n  three &&\n  four\noutro\n' > "$work/doc.md"
expect "whole run, indented continuation lines" 0 ""

printf 'one &&\ntwo &&\nthree &&\nfour\n' > "$work/doc.md"
expect "run at the very start and end of the file" 0 ""

printf 'one &&\ntwo &&\nnote\none &&\ntwo &&\nthree &&\nfour\n' > "$work/doc.md"
expect "incomplete run followed by a whole run" 0 ""

printf 'two &&\nthree &&\nfour\n' > "$work/doc.md"
expect "first line missing" 1 "$(fail_message 'one &&')"

printf 'one &&\ntwo &&\nthree &&\n' > "$work/doc.md"
expect "last line missing" 1 "$(fail_message 'four')"

printf 'one &&\nthree &&\nfour\n' > "$work/doc.md"
expect "middle line missing" 1 "$(fail_message 'two &&')"

printf 'one &&\ntwo &&\nfour\nthree &&\n' > "$work/doc.md"
expect "two lines swapped" 1 "$(fail_message 'three &&')"

printf 'one &&\ntwo &&\nthree\nfour\n' > "$work/doc.md"
expect "&& dropped from a line" 1 "$(fail_message 'three &&')"

printf 'one &&\ntwo &&\nthree &&\necho ready\nfour\n' > "$work/doc.md"
expect "command inserted before the last line" 1 "$(fail_message 'four')"

: > "$work/doc.md"
expect "empty file" 1 "$(fail_message 'one &&')"

wanted_lines=('**macOS**' '' 'check')
printf '**macOS**\n\ncheck\n' > "$work/doc.md"
expect "blank line present" 0 ""

printf '**macOS**\ncheck\n' > "$work/doc.md"
expect "blank line missing" 1 "$(fail_message '<blank line>')"

printf '**macOS**\n\n# check\n' > "$work/doc.md"
expect "line after the blank line changed" 1 "$(fail_message 'check')"

wanted_lines=('' 'check')
printf 'intro\ncheck\n' > "$work/doc.md"
expect "blank first line missing" 1 "$(fail_message '<blank line>')"

wanted_lines=('check' '')
printf 'check\n\n' > "$work/doc.md"
expect "blank last line present" 0 ""

printf 'check\n' > "$work/doc.md"
expect "blank last line missing" 1 "$(fail_message '<blank line>')"

if [ "$failures" -ne 0 ]; then
  echo "$failures require_ordered_lines case(s) failed" >&2
  exit 1
fi
echo "require_ordered_lines boundary cases passed"
