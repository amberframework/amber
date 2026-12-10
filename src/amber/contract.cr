# Boundary contracts: each parameter's boundary stated once, as an annotation
# where the parameter is declared. From it come the guard that refuses a value
# outside the bound, the boundary specs (`require "amber/contract/spec"`), the
# boundary section of the method's documentation, and its JSON Schema.
require "./contract/annotations"
require "./contract/boundary_error"
require "./contract/method_contract"
require "./contract/enforced"
