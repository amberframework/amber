# A spec program for spec/spec_support/example_deadline_spec.cr. Its first
# example waits on a channel nobody sends to when EXAMPLE_DEADLINE_FIXTURE is
# "hang", and returns at once otherwise; its second example prints a line,
# so the parent can tell whether the run went on past the first.
require "spec"
require "../../support/example_deadline"

describe "a spec program under the per-example deadline" do
  it "waits on a channel nobody sends to" do
    Channel(Nil).new.receive if ENV["EXAMPLE_DEADLINE_FIXTURE"]? == "hang"
  end

  it "runs after the first example" do
    puts "the second example ran"
  end
end
