require "spec"
require "../../../../src/amber/router/engine"
require "../../../support/helpers/allocation_helper"

# The engine specs run without the main spec helper, so they include the
# allocation helper here for `expect_allocation_under`.
include AllocationHelper

def build
  Amber::Router::RouteSet(Symbol).new.tap do |router|
    router.add "/get", :root
  end
end

def build(&block)
  router = build
  with router yield
  router
end
