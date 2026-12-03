module Amber::Router::RouteAudit
  # One path a drawn route answers, after its optional `( )` parts are
  # expanded, read back from the router's tree so its parameter rules are the
  # ones the router applies.
  struct ExpandedPath
    getter route : Route
    # The route's index in `Router#list_of_drawn_routes`.
    getter drawn_order : Int32
    # The lowercase verb the tree files this path under (`get`).
    getter verb : String
    getter list_of_elements : Array(PathElement)
    # The router's priority: lower wins. The order paths were added in.
    getter priority : Int32
    # The path as the tree stores it, verb first (`get/pets/:id`).
    getter stored_path : String

    def initialize(@route : Route, @drawn_order : Int32, @verb : String, @list_of_elements : Array(PathElement), @priority : Int32, @stored_path : String)
    end

    # The path without its verb, as a reader writes it (`/pets/:id`).
    def readable_path : String
      return "/" if @list_of_elements.empty?
      String.build do |io|
        @list_of_elements.each { |element| io << '/' << element.text }
      end
    end

    # Fixed words, parameter rules and glob positions, with parameter names
    # dropped: two paths with the same key match exactly the same requests.
    def shape_key : String
      @list_of_elements.join('/', &.shape_key)
    end
  end
end
