require "../../../spec_helper"

# A GET route drawn outside the DSL, named "R<index>" for the report.
private def normalized_audit_route(index : Int32, path : String) : Amber::Router::Route
  Amber::Router::Route.new("GET", path, ->(context : HTTP::Server::Context) { }, :show, :web, Amber::Router::Scope.new, "R#{index}")
end

private def matched_controller(router : Amber::Router::Router, path : String) : String?
  router.match("GET", path).payload?.try(&.controller)
end

describe Amber::Router::RouteAudit::AuditRouteTable do
  describe "#perform" do
    it "finds routes drawn with dot segments or unreserved escapes in the tree" do
      router = Amber::Router::Router.new
      router.add(normalized_audit_route(0, "/../post/items"))
      router.add(normalized_audit_route(1, "/users/%7Ejoe(/%61)"))
      matched_controller(router, "/post/items").should eq "R0"
      matched_controller(router, "/users/~joe/a").should eq "R1"
      Amber::Router::RouteAudit::AuditRouteTable.new(router).perform.list_of_findings.should be_empty
    end

    context "at the boundary: a resource that normalizes to the root" do
      it "finds the route in the tree" do
        router = Amber::Router::Router.new
        router.add(normalized_audit_route(0, "/.."))
        matched_controller(router, "/").should eq "R0"
        Amber::Router::RouteAudit::AuditRouteTable.new(router).perform.list_of_findings.should be_empty
      end
    end

    context "just past the boundary: a later glob replaces a normalized path" do
      it "reports the normalized path as dropped" do
        router = Amber::Router::Router.new
        router.add(normalized_audit_route(0, "/%64ocs/*page/edit"))
        router.add(normalized_audit_route(1, "/docs/*path"))
        matched_controller(router, "/docs/a/edit").should_not eq "R0"
        report = Amber::Router::RouteAudit::AuditRouteTable.new(router).perform
        dropped = report.list_of_findings.find { |finding| finding.path == "/docs/*page/edit" }.should_not be_nil
        dropped.category.should eq Amber::Router::RouteAudit::Finding::Category::NeverMatches
        dropped.other_path.should eq "/docs/*path"
      end
    end
  end
end
