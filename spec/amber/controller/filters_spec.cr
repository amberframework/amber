require "../../spec_helper"

module Amber::Controller
  describe Base do
    describe "controller before and after filters" do
      context "registering action filters" do
        it "registers a before action" do
          controller = build_controller
          controller.before_filters

          before_filters = controller.filters[:before]
          before_filters.size.should eq 6
        end

        it "registers a after action" do
          controller = build_controller
          controller.after_filters

          after_filters = controller.filters[:after]
          after_filters.size.should eq 3
        end
      end

      context "running filters" do
        it "runs before filters" do
          controller = build_controller
          controller.run_before_filter(:index)
          controller.total.should eq 4
        end

        it "runs except filters on before" do
          controller = build_controller
          controller.run_before_filter(:world)
          controller.total.should eq 5
        end

        it "runs after filters" do
          controller = build_controller
          controller.run_after_filter(:index)
          controller.total.should eq 2
        end

        it "runs except filters on after" do
          controller = build_controller
          controller.run_after_filter(:new)
          controller.total.should eq 1
        end
      end
    end
  end
end

# Controllers for the filter chain specs below. Each filter records its name
# in `list_of_filter_names_run`, so a spec can read the order filters ran in.
class FilterChainParentController < Amber::Controller::Base
  getter list_of_filter_names_run = [] of String

  before_action do
    all { list_of_filter_names_run << "parent_all" }
    only :show { list_of_filter_names_run << "parent_show" }
  end

  after_action do
    all { list_of_filter_names_run << "parent_after" }
  end

  def show
    "Show"
  end

  def index
    "Index"
  end
end

class FilterChainChildController < FilterChainParentController
  before_action do
    all { list_of_filter_names_run << "child_all" }
  end

  after_action do
    all { list_of_filter_names_run << "child_after" }
  end
end

class FilterChainGrandchildController < FilterChainChildController
  before_action do
    all { list_of_filter_names_run << "grandchild_all" }
  end
end

class FilterChainChildWithoutFiltersController < FilterChainParentController
end

class FilterChainTwoBlocksController < Amber::Controller::Base
  getter list_of_filter_names_run = [] of String

  before_action do
    all { list_of_filter_names_run << "first_block" }
  end

  before_action do
    all { list_of_filter_names_run << "second_block" }
  end

  def show
    "Show"
  end
end

class FilterChainHaltingController < Amber::Controller::Base
  getter list_of_filter_names_run = [] of String

  before_action do
    all { list_of_filter_names_run << "first_all" }
    all do
      list_of_filter_names_run << "redirecting_all"
      redirect_to("/login") if params["stop_at"]? == "all"
    end
    all { list_of_filter_names_run << "later_all" }
    except :index do
      list_of_filter_names_run << "halting_except"
      halt!(403, "Forbidden") if params["stop_at"]? == "except"
    end
    only :show { list_of_filter_names_run << "show_only" }
  end

  def show
    "Show"
  end

  def index
    "Index"
  end
end

class FilterChainHaltingParentController < Amber::Controller::Base
  getter list_of_filter_names_run = [] of String

  before_action do
    all do
      list_of_filter_names_run << "parent_halts"
      halt!(401, "Sign in")
    end
  end

  def show
    "Show"
  end
end

class FilterChainHaltingChildController < FilterChainHaltingParentController
  before_action do
    all { list_of_filter_names_run << "child_all" }
  end
end

class FilterChainEmptyBeforeController < Amber::Controller::Base
  before_action do
  end

  def index
    "Index"
  end
end

class FilterChainEmptyAfterController < Amber::Controller::Base
  after_action do
  end

  def index
    "Index"
  end
end

private def build_filter_chain_controller(controller_class, query = "")
  request = HTTP::Request.new("GET", "/filters?#{query}")
  context = create_context(request)
  {controller_class.new(context), context}
end

describe "before_action and after_action chains" do
  context "across subclasses" do
    it "runs the parent's filters, then the child's, for one level" do
      controller, context = build_filter_chain_controller(FilterChainChildController)
      controller.run_before_filter(:show)
      controller.list_of_filter_names_run.should eq ["parent_all", "child_all", "parent_show"]
    end

    it "runs every ancestor's filters for two levels" do
      controller, context = build_filter_chain_controller(FilterChainGrandchildController)
      controller.run_before_filter(:index)
      controller.list_of_filter_names_run.should eq ["parent_all", "child_all", "grandchild_all"]
    end

    it "runs the parent's filters in a subclass that declares none" do
      controller, context = build_filter_chain_controller(FilterChainChildWithoutFiltersController)
      controller.run_before_filter(:show)
      controller.list_of_filter_names_run.should eq ["parent_all", "parent_show"]
    end

    it "runs the parent's after filters before the child's" do
      controller, context = build_filter_chain_controller(FilterChainChildController)
      controller.run_after_filter(:show)
      controller.list_of_filter_names_run.should eq ["parent_after", "child_after"]
    end

    it "keeps both before_action blocks declared in one class" do
      controller, context = build_filter_chain_controller(FilterChainTwoBlocksController)
      controller.run_before_filter(:show)
      controller.list_of_filter_names_run.should eq ["first_block", "second_block"]
    end
  end

  context "when a filter halts the request" do
    it "runs every filter when none halts" do
      controller, context = build_filter_chain_controller(FilterChainHaltingController)
      controller.run_before_filter(:show)
      controller.list_of_filter_names_run.should eq ["first_all", "redirecting_all", "later_all", "halting_except", "show_only"]
      context.content.should be_nil
    end

    it "stops after a redirect_to in an `all` filter" do
      controller, context = build_filter_chain_controller(FilterChainHaltingController, "stop_at=all")
      controller.run_before_filter(:show)
      controller.list_of_filter_names_run.should eq ["first_all", "redirecting_all"]
      controller.response.status_code.should eq 302
      context.content.should eq "Redirecting to /login"
    end

    it "stops after a halt! in an `except` filter" do
      controller, context = build_filter_chain_controller(FilterChainHaltingController, "stop_at=except")
      controller.run_before_filter(:show)
      controller.list_of_filter_names_run.should eq ["first_all", "redirecting_all", "later_all", "halting_except"]
      controller.response.status_code.should eq 403
      context.content.should eq "Forbidden"
    end

    it "stops a child's filters when a parent's filter halts" do
      controller, context = build_filter_chain_controller(FilterChainHaltingChildController)
      controller.run_before_filter(:show)
      controller.list_of_filter_names_run.should eq ["parent_halts"]
      controller.response.status_code.should eq 401
    end
  end

  context "with an empty block" do
    it "runs an empty before_action without error" do
      controller, context = build_filter_chain_controller(FilterChainEmptyBeforeController)
      controller.run_before_filter(:index)
      context.content.should be_nil
    end

    it "runs an empty after_action without error" do
      controller, context = build_filter_chain_controller(FilterChainEmptyAfterController)
      controller.run_after_filter(:index)
      context.content.should be_nil
    end
  end
end
