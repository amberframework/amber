require "../../spec_helper"

# Type-checks one program under spec/fixtures/compile/pubsub_removal in a
# child process, so its intended compile error fails only this example.
private def type_check_removal_fixture(name : String) : {Process::Status, String}
  fixture_path = File.expand_path("../../fixtures/compile/pubsub_removal/#{name}.cr", __DIR__)
  compiler_output = IO::Memory.new
  status = Process.run(
    FixtureCompiler.executable,
    ["build", "--no-codegen", "--no-color", fixture_path],
    output: compiler_output,
    error: compiler_output,
  )
  {status, compiler_output.to_s}
end

private TOPIC_REMOVAL_ERROR  = "Error: Amber::Adapters::PubSubAdapter: RefusedRemovalAdapter#unsubscribe must take exactly one positional parameter (no splat, double splat, extra parameter, block or forall) so Amber can retire channel registrations when it runs"
private MODULE_REMOVAL_ERROR = "Error: Amber::Adapters::PubSubAdapter: RefusedRemovalAdapter#unsubscribe comes from the included module SharedRemoval; define unsubscribe with the same parameters in RefusedRemovalAdapter itself (it may call super) so Amber can retire channel registrations when it runs"
private ALL_REMOVAL_ERROR    = "Error: Amber::Adapters::PubSubAdapter: RefusedRemovalAdapter#unsubscribe_all must take no parameters (no splat, double splat, block or defaulted parameter) so Amber can retire channel registrations when it runs"

# Each shape satisfies `abstract def unsubscribe(topic : String) : Nil` (or
# `unsubscribe_all : Nil`) on its own, but the removal wrapper cannot repeat it
# exactly. The accepted edge, one positional parameter with or without a
# restriction, is covered in reliability_spec.cr by UnrestrictedRemovalAdapter
# and the restricted adapters beside it.
private LIST_OF_REFUSED_REMOVAL_SHAPES = [
  {"extra_defaulted_parameter", "unsubscribe(topic : String, reason : String? = nil)", 17, TOPIC_REMOVAL_ERROR},
  {"splat_topics", "unsubscribe(*topics : String)", 17, TOPIC_REMOVAL_ERROR},
  {"double_splat_options", "unsubscribe(topic : String, **options)", 17, TOPIC_REMOVAL_ERROR},
  {"forall_topic", "unsubscribe(topic : T) forall T", 17, TOPIC_REMOVAL_ERROR},
  {"unsubscribe_all_with_parameter", "unsubscribe_all(force : Bool = false)", 21, ALL_REMOVAL_ERROR},
  {"module_provided_unsubscribe", "unsubscribe from an included module", 7, MODULE_REMOVAL_ERROR},
  {"module_unsubscribe_beside_other_overload", "a module unsubscribe(topic : String) beside a body unsubscribe(topic : Symbol)", 8, MODULE_REMOVAL_ERROR},
]

describe "custom pub/sub adapter removal signatures" do
  LIST_OF_REFUSED_REMOVAL_SHAPES.each do |fixture_name, shape, line, expected_error|
    it "just past the accepted shape: refuses to compile #{shape}, naming the adapter and the supported shape" do
      status, compiler_output = type_check_removal_fixture(fixture_name)
      status.success?.should be_false
      compiler_output.should contain("pubsub_removal/#{fixture_name}.cr:#{line}:")
      compiler_output.should contain(expected_error)
    end
  end
end
