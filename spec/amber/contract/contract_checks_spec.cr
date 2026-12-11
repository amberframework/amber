require "../../spec_helper"

# Type-checks one program under spec/fixtures/compile/contract in a child
# process, so its intended compile error fails only this example.
private def type_check_contract_fixture(name : String) : {Process::Status, String}
  fixture_path = File.expand_path("../../fixtures/compile/contract/#{name}.cr", __DIR__)
  compiler_output = IO::Memory.new
  status = Process.run(
    FixtureCompiler.executable,
    ["build", "--no-codegen", "--no-color", fixture_path],
    output: compiler_output,
    error: compiler_output,
  )
  {status, compiler_output.to_s}
end

private LIST_OF_REFUSED_CONTRACTS = [
  {"range_with_float_bounds", "Amber::Contract: RangeWithFloatBounds#scale *factor*: Range needs integer min and max"},
  {"range_min_above_max", "Amber::Contract: RangeMinAboveMax#page *number*: Range min 10 is above max 1"},
  {"range_default_outside", "Amber::Contract: RangeDefaultOutside#page *number*: the default 10 is outside 1..9"},
  {"nilable_without_nil_means", "Amber::Contract: NilableWithoutNilMeans#page *number* admits nil; say what nil means with nil_means"},
  {"size_with_unknown_unit", %(Amber::Contract: SizeWithUnknownUnit#rename *first_name*: Size needs min, max and a unit of "bytes", "characters" or "elements")},
  {"unbounded_without_example", "Amber::Contract: UnboundedWithoutExample#label *text*: Unbounded needs reason and example"},
  {"contract_on_method_with_block", "Amber::Contract: ContractOnMethodWithBlock#each_page takes a block; contracts cover methods without blocks only"},
  {"contract_with_named_only_parameters", "Amber::Contract: ContractWithNamedOnlyParameters#page takes a splat or named-only parameters; contracts cover plain parameters only"},
  {"contract_with_forall", "Amber::Contract: ContractWithForall#page uses forall; contracts cover methods with concrete parameter types only"},
  {"override_without_contract", "Amber::Contract: ChildWithoutContract#page overrides a contracted method of ParentWithContract without restating its contract"},
  {"class_method_override_without_contract", "Amber::Contract: ChildBuilder.build overrides a contracted method of ParentBuilder without restating its contract"},
  {"range_on_float_parameter", "Amber::Contract: RangeOnFloatParameter#scale *factor*: Range covers integer parameters; Float64 is not one"},
  {"elements_size_without_example_element", "Amber::Contract: ElementsSizeWithoutExampleElement#tag *list_of_tags*: an elements Size covers an Array parameter and needs example_element"},
  {"override_with_renamed_parameter", "Amber::Contract: ChildPagerWithRenamedParameter#page overrides a contracted method of ParentPager without restating its contract"},
  {"grandchild_override_without_contract", "Amber::Contract: LeafLimiter#limit overrides a contracted method of MiddleLimiter without restating its contract"},
  {"struct_includer_override_without_contract", "Amber::Contract: StructPager#page overrides a contracted method of PagedModule without restating its contract"},
  {"override_with_untyped_parameter", "Amber::Contract: UntypedChildPager#page overrides a contracted method of UntypedParentPager without restating its contract"},
  {"override_with_wider_type", "Amber::Contract: WideChildPager#page overrides a contracted method of WideParentPager without restating its contract"},
  {"override_with_alias_type", "Amber::Contract: AliasChildPager#page overrides a contracted method of AliasParentPager without restating its contract"},
  {"indirect_module_includer_override", "Amber::Contract: IndirectPager#page overrides a contracted method of InnerPagedModule without restating its contract"},
  {"lone_unbounded_without_example", "Amber::Contract: LoneUnboundedWithoutExample#label *text*: Unbounded needs reason and example"},
]

describe Amber::Contract::Enforced do
  describe "a contract that cannot hold" do
    LIST_OF_REFUSED_CONTRACTS.each do |fixture_name, expected_error|
      it "refuses to compile #{fixture_name.tr("_", " ")}, naming the method and the reason" do
        status, compiler_output = type_check_contract_fixture(fixture_name)
        status.success?.should be_false
        compiler_output.should contain("Error: #{expected_error}")
      end
    end
  end
end
