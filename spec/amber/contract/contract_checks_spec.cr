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
  {"override_without_contract", "Amber::Contract: ChildWithoutContract#page shares its name with a contracted method of ParentWithContract; state a contract (Range, Size or Unbounded) on each of its parameters"},
  {"class_method_override_without_contract", "Amber::Contract: ChildBuilder.build shares its name with a contracted method of ParentBuilder; state a contract (Range, Size or Unbounded) on each of its parameters"},
  {"range_on_float_parameter", "Amber::Contract: RangeOnFloatParameter#scale *factor*: Range covers integer parameters; Float64 is not one"},
  {"elements_size_without_example_element", "Amber::Contract: ElementsSizeWithoutExampleElement#tag *list_of_tags*: an elements Size covers an Array parameter and needs example_element"},
  {"override_with_renamed_parameter", "Amber::Contract: ChildPagerWithRenamedParameter#page shares its name with a contracted method of ParentPager; state a contract (Range, Size or Unbounded) on each of its parameters"},
  {"grandchild_override_without_contract", "Amber::Contract: LeafLimiter#limit shares its name with a contracted method of MiddleLimiter; state a contract (Range, Size or Unbounded) on each of its parameters"},
  {"struct_includer_override_without_contract", "Amber::Contract: StructPager#page shares its name with a contracted method of PagedModule; state a contract (Range, Size or Unbounded) on each of its parameters"},
  {"override_with_untyped_parameter", "Amber::Contract: UntypedChildPager#page shares its name with a contracted method of UntypedParentPager; state a contract (Range, Size or Unbounded) on each of its parameters"},
  {"override_with_wider_type", "Amber::Contract: WideChildPager#page shares its name with a contracted method of WideParentPager; state a contract (Range, Size or Unbounded) on each of its parameters"},
  {"override_with_alias_type", "Amber::Contract: AliasChildPager#page shares its name with a contracted method of AliasParentPager; state a contract (Range, Size or Unbounded) on each of its parameters"},
  {"indirect_module_includer_override", "Amber::Contract: IndirectPager#page shares its name with a contracted method of InnerPagedModule; state a contract (Range, Size or Unbounded) on each of its parameters"},
  {"override_with_rooted_type", "Amber::Contract: RootedChildPager#page shares its name with a contracted method of RootedParentPager; state a contract (Range, Size or Unbounded) on each of its parameters"},
  {"generic_subclass_override_without_contract", "Amber::Contract: IntegerSlotBox#put shares its name with a contracted method of SlotBox(Int32); state a contract (Range, Size or Unbounded) on each of its parameters"},
  {"six_levels_of_modules_override", "Amber::Contract: SixLevelPager#page shares its name with a contracted method of LevelOneModule; state a contract (Range, Size or Unbounded) on each of its parameters"},
  {"override_with_extra_defaulted_parameter", "Amber::Contract: ExtraParameterChildPager#page shares its name with a contracted method of ExtraParameterParentPager; state a contract (Range, Size or Unbounded) on each of its parameters"},
  {"override_dropping_defaulted_parameter", "Amber::Contract: FewerParameterChildPager#page shares its name with a contracted method of FewerParameterParentPager; state a contract (Range, Size or Unbounded) on each of its parameters"},
  {"overload_with_other_types_without_contract", "Amber::Contract: TextOverloadChildPager#page shares its name with a contracted method of TextOverloadParentPager; state a contract (Range, Size or Unbounded) on each of its parameters"},
  {"override_bounding_only_some_parameters", "Amber::Contract: PartialChildWindow#window shares its name with a contracted method of PartialParentWindow; state a contract (Range, Size or Unbounded) on each of its parameters"},
  {"override_with_double_splat", "Amber::Contract: DoubleSplatChildPager#page shares its name with a contracted method of DoubleSplatParentPager and takes a splat; give it plain parameters, each with a contract (Range, Size or Unbounded)"},
  {"plain_module_mixed_into_subclass", "Amber::Contract: UnguardedPageMixin#page shares its name with a contracted method of MixinParentPager; state a contract (Range, Size or Unbounded) on each of its parameters"},
  {"plain_module_extended_by_subclass", "Amber::Contract: UnguardedBuildExtension#build (extended by ExtendChildBuilder) shares its name with a contracted class method of ExtendParentBuilder; state a contract (Range, Size or Unbounded) on each of its parameters"},
  {"lone_unbounded_without_example", "Amber::Contract: LoneUnboundedWithoutExample#label *text*: Unbounded needs reason and example"},
]

describe Amber::Contract::Enforced do
  describe "a module included through other modules" do
    it "at the boundary: compiles and guards through exactly 32 levels of modules" do
      fixture_path = File.expand_path("../../fixtures/compile/contract/module_chain_of_32_levels.cr", __DIR__)
      program_output = IO::Memory.new
      status = Process.run(FixtureCompiler.executable, ["run", "--no-color", fixture_path], output: program_output, error: program_output)
      program_output.to_s.should contain("ChainedPager#page(10) refused: ModuleLevel0#page: number must be in 1..9, got 10")
      status.success?.should be_true
    end

    it "just past the boundary: refuses 33 levels of modules, naming the module past the limit" do
      status, compiler_output = type_check_contract_fixture("module_chain_of_33_levels")
      status.success?.should be_false
      compiler_output.should contain("Error: Amber::Contract: ModuleLevel33 includes contracted module ModuleLevel0 through more than 32 levels of modules")
    end
  end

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
