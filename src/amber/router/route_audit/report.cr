module Amber::Router::RouteAudit
  # What `AuditRouteTable` found, with the size of the route table.
  struct Report
    include JSON::Serializable

    getter list_of_findings : Array(Finding)
    # Routes drawn by the application's own lines (HEAD and OPTIONS
    # companions not counted).
    getter declared_route_count : Int32
    # Every route in the table, companions included.
    getter drawn_route_count : Int32
    # Paths in the tree once optional `( )` parts are expanded.
    getter expanded_path_count : Int32
    # Segments in the router's tree (see `RouteSet#node_count`).
    getter node_count : Int32
    # Bytes allocated to build the route tree from the drawn routes. Read from
    # the process-wide `GC.stats`, so it is approximate: allocations other
    # fibers make at the same time are counted too.
    getter table_bytes : Int64

    def initialize(@list_of_findings, @declared_route_count, @drawn_route_count, @expanded_path_count, @node_count, @table_bytes)
    end

    def error_count : Int32
      @list_of_findings.count(&.error?)
    end

    def warning_count : Int32
      @list_of_findings.size - error_count
    end

    def has_errors? : Bool
      error_count > 0
    end

    # 1 when the table holds a duplicate, shadowed or never-matching route,
    # 0 otherwise: the status `amber routes --check` exits with.
    def exit_status : Int32
      has_errors? ? 1 : 0
    end

    # Writes the findings, then the summary, for a terminal. File paths
    # under *relative_to* (the app's root, say) are written relative to it.
    def print_text(io : IO, relative_to : String? = nil) : Nil
      @list_of_findings.each { |finding| finding.write_text(io, relative_to) }
      io << "\n" unless @list_of_findings.empty?
      io << "Route table: " << declared_route_count << " routes declared (" << drawn_route_count
      io << " with HEAD and OPTIONS companions, " << expanded_path_count << " paths), "
      io << node_count << " tree nodes, " << table_bytes << " bytes to build.\n"
      io << error_count << (error_count == 1 ? " error, " : " errors, ")
      io << warning_count << (warning_count == 1 ? " warning.\n" : " warnings.\n")
    end
  end
end
