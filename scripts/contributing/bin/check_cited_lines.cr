# Checks every `path:line` citation in the Markdown files named on the
# command line against the checkout in the current directory, and exits 1
# when one points at a file that is gone or a line past its end. Rule
# amber-review/citations-match-head in docs/contributing/review_rules.yml.
#
#   gh pr view 1234 --json body --jq .body > body.md
#   crystal run scripts/contributing/bin/check_cited_lines.cr -- body.md docs/rfc-map.md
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
