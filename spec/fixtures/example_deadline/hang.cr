# A spec program for spec/spec_support/example_deadline_spec.cr. Its first
# example waits on a channel nobody sends to when EXAMPLE_DEADLINE_FIXTURE is
# "hang", and returns at once otherwise; its second example prints a line,
# so the parent can tell whether the run went on past the first.
# EXAMPLE_DEADLINE_FIXTURE_ALLOW, when set, is the whole number of seconds
# this file allows its examples through `ExampleDeadline.allow`.
require "spec"
require "../../support/example_deadline"

if allowed_seconds = ENV["EXAMPLE_DEADLINE_FIXTURE_ALLOW"]?
  ExampleDeadline.allow(allowed_seconds.to_i.seconds, __FILE__)
end

# Set when the first example returns, so the second can tell it did.
first_example_returned = Atomic(Bool).new(false)

describe "a spec program under the per-example deadline" do
  it "waits on a channel nobody sends to" do
    Channel(Nil).new.receive if ENV["EXAMPLE_DEADLINE_FIXTURE"]? == "hang"
    ENV["EXAMPLE_DEADLINE_FIXTURE"]?.should eq "return"
    first_example_returned.set(true)
  end

  it "runs after the first example" do
    puts "the second example ran"
    first_example_returned.get.should be_true
  end
end
