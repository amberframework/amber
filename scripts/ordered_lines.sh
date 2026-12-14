# Sourced by the doc checks. require_ordered_lines DOC LINE... passes when DOC
# holds the given lines as one unbroken run, in order. Leading indentation is
# ignored, so a command continued inside a code block still counts as a line.
# On failure it names the line expected right after the longest matching run,
# which is the line that is missing, moved or interrupted, and exits 1.
# scripts/ordered_lines_test.sh holds its boundary cases.
require_ordered_lines() {
  local doc="$1"
  shift
  local missing
  missing="$(printf '%s\n' "$@" | awk '
    NR == FNR { wanted[++count] = $0; next }
    found == count { next }
    {
      line = $0
      sub(/^[ \t]+/, "", line)
      if (line == wanted[found + 1]) found++
      else if (line == wanted[1]) found = 1
      else found = 0
      if (found > longest) longest = found
    }
    END { if (found < count) print wanted[longest + 1] }' - "$doc")"
  if [ -n "$missing" ]; then
    echo "$doc does not have the Homebrew install lines as one unbroken, ordered run; expected next: $missing" >&2
    exit 1
  fi
}
