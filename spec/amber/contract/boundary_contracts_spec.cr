require "../../spec_helper"
require "../../../src/amber/contract/spec"

# The boundary specs of every contracted method, written from the contracts
# themselves. A change to a contract changes these specs with it.
Amber::Contract.describe_boundaries(Amber::Pipe::Compression)
Amber::Contract.describe_boundaries(Amber::Controller::Helpers::TextHelpers) { build_controller }
