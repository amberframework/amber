require "./route_audit/path_element"
require "./route_audit/expanded_path"
require "./route_audit/rule_relation"
require "./route_audit/segment_symbol"
require "./route_audit/path_language"
require "./route_audit/finding"
require "./route_audit/report"
require "./route_audit/audit_route_table"

module Amber::Router
  # Finds routes the router can never reach, and routes whose winner a reader
  # may not expect, so they can be removed or reordered.
  #
  # The audit follows the default (span) router exactly, as its specs record:
  #
  # - Among all routes that match a request with the same verb, the one drawn
  #   first wins, whatever mix of fixed, `:parameter` and `*glob` segments
  #   they have. A later route is reached only by requests no earlier route
  #   matches.
  # - A request constraint (a `constraint` block) is checked after the winner
  #   is chosen. When it rejects the request, the routes drawn later on the
  #   same tree path (same verb, same path as written) are tried in drawn
  #   order (`HTTP::Request#matched_route`); when none takes it, the answer
  #   is 404. A later route on another path is never tried. On a path that
  #   ends in a response extension (`/export.json`) nothing is handed on yet.
  # - A `*glob` matches one or more whole segments.
  # - A position in the tree holds one glob. A later route that draws a glob
  #   with another name at the same position replaces the earlier glob and
  #   every route below it.
  # - Routes that share a `:name` segment at the same position share its
  #   parameter rule; the first route drawn through it sets the rule.
  #
  # ```
  # report = Amber::Router::RouteAudit::AuditRouteTable.new(Amber::Server.router).perform
  # report.print_text(STDOUT)
  # exit report.exit_status
  # ```
  module RouteAudit
  end
end
