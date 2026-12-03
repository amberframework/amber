module Amber::Router::RouteAudit
  # One path a drawn route answers, after its optional `( )` parts are
  # expanded, read back from the router's tree so its parameter rules are the
  # ones the router applies.
  struct ExpandedPath
    getter route : DrawnRoute
    # The route's index in `Router#list_of_drawn_routes`.
    getter drawn_order : Int32
    # The lowercase verb the tree files this path under (`get`).
    getter verb : String
    getter list_of_elements : Array(PathElement)
    # The router's priority: lower wins. The order paths were added in.
    getter priority : Int32
    # The path as the tree stores it, verb first (`get/pets/:id`).
    getter stored_path : String

    def initialize(@route : DrawnRoute, @drawn_order : Int32, @verb : String, @list_of_elements : Array(PathElement), @priority : Int32, @stored_path : String)
    end

    # The path without its verb, as a reader writes it (`/pets/:id`).
    def readable_path : String
      return "/" if @list_of_elements.empty?
      String.build do |io|
        @list_of_elements.each { |element| io << '/' << element.text }
      end
    end

    # True when the router can match this path at all. It never matches a
    # path with two globs: the part after a glob is matched without
    # descending into another glob, which keeps a lookup linear in the
    # request's segment count.
    def matchable? : Bool
      @list_of_elements.count(&.kind.glob?) <= 1
    end

    # True when both paths match exactly the same requests: same words,
    # rules (by value) and glob positions, whatever the parameter names.
    def same_shape?(other : ExpandedPath) : Bool
      return false unless @list_of_elements.size == other.list_of_elements.size
      @list_of_elements.zip(other.list_of_elements).all? { |(mine, theirs)| mine.same_shape?(theirs) }
    end
  end
end
