require "../../spec_helper"

# Type-checks one program under spec/fixtures/compile/schema in a child
# process, so its intended compile error fails only this example.
private def type_check_schema_fixture(name : String) : {Process::Status, String}
  fixture_path = File.expand_path("../../fixtures/compile/schema/#{name}.cr", __DIR__)
  compiler_output = IO::Memory.new
  status = Process.run(
    FixtureCompiler.executable,
    ["build", "--no-codegen", "--no-color", fixture_path],
    output: compiler_output,
    error: compiler_output,
  )
  {status, compiler_output.to_s}
end

describe "Amber::Schema::DSL.validates compile-time checks (#1551)" do
  context "just past the boundary: a block with a second argument" do
    it "names the one argument a field block receives" do
      status, output = type_check_schema_fixture("validates_field_block_with_two_arguments")
      status.success?.should be_false
      output.should contain("validates :price passes one argument to its block, the field's value; this block takes 2 (value, extra)")
    end

    it "names the one argument a schema-level block receives" do
      status, output = type_check_schema_fixture("validates_block_with_two_arguments")
      status.success?.should be_false
      output.should contain("validates passes one argument to its block, the validation context; this block takes 2 (context, extra)")
    end
  end

  context "when the block is missing" do
    it "says a field validator needs a block" do
      status, output = type_check_schema_fixture("validates_field_without_block")
      status.success?.should be_false
      output.should contain("validates :price needs a block, such as validates :price do |value| ... end")
    end

    it "says a schema-level validator needs a block" do
      status, output = type_check_schema_fixture("validates_without_block")
      status.success?.should be_false
      output.should contain("validates needs a block, such as validates do |context| ... end")
    end
  end
end

describe "Amber::Schema compile-time checks of validates_if and validate (#2254)" do
  context "just past the boundary: a block with a second argument" do
    it "names the one argument a validates_if block receives" do
      status, output = type_check_schema_fixture("validates_if_block_with_two_arguments")
      status.success?.should be_false
      output.should contain("validates_if passes one argument to its block, the validation context; this block takes 2 (context, extra)")
    end

    it "names the one argument a validate block receives" do
      status, output = type_check_schema_fixture("validate_block_with_two_arguments")
      status.success?.should be_false
      output.should contain("validate passes one argument to its block, the validation context; this block takes 2 (context, extra)")
    end
  end

  context "when validate gets a method name and a block" do
    it "says it takes one of the two" do
      status, output = type_check_schema_fixture("validate_method_name_with_a_block")
      status.success?.should be_false
      output.should contain("validate takes a method name or a block; this call has both check_price and a block")
    end
  end

  context "when the block is missing" do
    it "says validates_if needs a block" do
      status, output = type_check_schema_fixture("validates_if_without_block")
      status.success?.should be_false
      output.should contain("validates_if needs a block, such as validates_if condition do |context| ... end")
    end

    it "says validate needs a method name or a block" do
      status, output = type_check_schema_fixture("validate_without_block")
      status.success?.should be_false
      output.should contain("validate requires a method name or a block")
    end
  end
end

describe "Amber::Schema::DSL beside an app's own JSON constant (#2254)" do
  it "compiles, since the schema macros name types from the root" do
    status, output = type_check_schema_fixture("dsl_beside_an_app_json_constant")
    status.success?.should be_true, failure_message: output
  end
end
