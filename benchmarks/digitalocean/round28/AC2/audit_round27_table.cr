# Runs the route audit over the Round 27 benchmark table: the 1,000 filler
# routes and 2 measured routes that `benchmarks/schema_contract_http_server.cr`
# installs, drawn the same way (Route.new, in the same order). With
# `--filler-routes=10000` it audits the R10k stress table instead.
#
#   crystal-alpha run --release benchmarks/digitalocean/round28/AC2/audit_round27_table.cr -- --json=report.json
require "option_parser"
require "../../../../src/amber"

module Amber::Benchmarks::Round28::AuditRound27Table
  def self.unused_handler : HTTP::Server::Context -> Nil
    ->(context : HTTP::Server::Context) { context.response.print "unused" }
  end

  def self.install_round27_routes(router : Amber::Router::Router, filler_routes : Int32) : Nil
    filler_routes.times do |index|
      router.add(Amber::Route.new("GET", "/bench/filler/#{index}/:id", unused_handler, :show, :web, Amber::Router::Scope.new, "FillerController"))
    end
    router.add(Amber::Route.new("POST", "/bench/json-decode-only", unused_handler, :create, :web, Amber::Router::Scope.new, "Amber::Benchmarks::SchemaContractHTTP::BaselineController"))
    router.add(Amber::Route.new("POST", "/bench/validated", unused_handler, :create, :web, Amber::Router::Scope.new, "Amber::Benchmarks::SchemaContractHTTP::ValidatedController"))
  end
end

filler_routes = 1_000
json_path = nil.as(String?)
OptionParser.parse do |parser|
  parser.on("--filler-routes=COUNT", "Filler routes, as in Round 27 (default 1000)") { |value| filler_routes = value.to_i }
  parser.on("--json=PATH", "Also write the report as JSON") { |value| json_path = value }
end

router = Amber::Router::Router.new
Amber::Benchmarks::Round28::AuditRound27Table.install_round27_routes(router, filler_routes)
started = Time.instant
report = Amber::Router::RouteAudit::AuditRouteTable.new(router).perform
elapsed = Time.instant - started

report.print_text(STDOUT)
STDOUT.puts "Audit time: #{elapsed.total_milliseconds.round(1)} ms"
if path = json_path
  File.write(path, report.to_json)
end
exit report.exit_status
