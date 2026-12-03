module Amber::Router
  # A route as the router received it, with where the routing DSL drew it.
  # The router keeps these beside its tree, so `Route`, which the tree copies
  # into every lookup result, stays as small as before.
  struct DrawnRoute
    getter route : Route
    # The routes file and line that drew the route. Empty and 0 for a route
    # added outside the routing DSL.
    getter declared_in_file : String
    getter declared_on_line : Int32
    # True for the HEAD and OPTIONS routes that a `get`, `post` (and so on)
    # line draws on its own, beside the route the line names.
    getter? drawn_as_companion : Bool

    delegate verb, resource, scope, controller, action, constraints, trail, request_constraint, to: @route

    def initialize(@route : Route, @declared_in_file : String = "", @declared_on_line : Int32 = 0, @drawn_as_companion : Bool = false)
    end
  end
end
