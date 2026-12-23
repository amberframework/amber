require "spec"
require "../../../scripts/contributing/gate_result"

describe Contributing::GateResult do
  describe "#status_description" do
    it "keeps a summary of 140 characters whole" do
      Contributing::GateResult.new("context", Contributing::GateState::Success, "a" * 140).status_description.should eq "a" * 140
    end

    it "cuts a summary of 141 characters to 140, ending in three dots" do
      Contributing::GateResult.new("context", Contributing::GateState::Success, "a" * 141).status_description.should eq "a" * 137 + "..."
    end
  end
end
