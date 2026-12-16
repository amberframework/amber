# Checks every `path:line` citation in the Markdown files named on the
# command line against the checkout in the current directory, so run it
# from the repository root. Exits 1 when any citation has a problem (a file
# that is gone, a line past its end, line 0, a reversed range, a short
# `name.cr:N` cite whose row or paragraph names no such file or more than
# one, or a cite link that cannot be read or whose target, anchor or title
# names other code), printing one line each, and 2 when no file is named or
# a named file is missing. Rule
# amber-review/citations-match-head in docs/contributing/review_rules.yml.
#
#   gh pr view 1234 --json body --jq .body > "${TMPDIR:-/tmp}/body.md"
#   crystal run scripts/contributing/bin/check_cited_lines.cr -- "${TMPDIR:-/tmp}/body.md" docs/rfc-map.md
require "../cited_lines_in_document"

USAGE = "Usage: check_cited_lines MARKDOWN_FILE..."

if ARGV.empty?
  STDERR.puts USAGE
  exit 2
end

list_of_problems = [] of String
ARGV.each do |document_path|
  unless File.file?(document_path)
    STDERR.puts "#{document_path}: no such file"
    exit 2
  end
  cited_lines = Contributing::CitedLinesInDocument.new(File.read(document_path), Dir.current)
  cited_lines.list_of_problems.each { |problem| list_of_problems << "#{document_path}: #{problem}" }
end

list_of_problems.each { |problem| STDOUT.puts problem }
exit list_of_problems.empty? ? 0 : 1
