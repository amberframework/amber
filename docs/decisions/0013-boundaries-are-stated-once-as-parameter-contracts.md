# 0013. A method's boundaries are stated once, as contracts on its parameters

Date: 2026-12-10. Pull request: (this pull request). Issue: None (the project lead's ruling of 2026-12-10).

## What was chosen
A parameter's allowed range or size is written once, as an annotation where the parameter is
declared: `Amber::Contract::Range(min:, max:, nil_means:)`, `Amber::Contract::Size(min:, max:, unit:)`,
or `Amber::Contract::Unbounded(reason:, example:)` for a parameter with no bound. A type that
`include`s `Amber::Contract::Enforced` has each contracted method wrapped by a macro that raises
`Amber::Contract::BoundaryError` (an `ArgumentError`) for an argument outside its bound, then runs
the method as written. `Amber::Contract.describe_boundaries` writes the boundary specs from the same
annotations, and `Amber::Contract.describe_schema_boundaries` writes them for an endpoint's request
schema from its `field` bounds, which already drive validation and OpenAPI. The first two methods to
use contracts are `Amber::Pipe::Compression.new` (`level : Int8` in -1..9, `brotli_quality : UInt8?`
in 0..11) and `TextHelpers#word_wrap` (`line_width : UInt16` in 1..65,535).

## Why
The project lead ruled on 2026-12-10 that boundaries become annotations from which the boundary
specs, the documentation and the OpenAPI schema come, and that types are as strict as possible
(the smallest integer type that holds the range). A hand-written guard, its doc sentence and its
boundary specs were three copies of one fact that could drift apart.

## Evidence
`spec/amber/contract/` passes on this branch; the generated specs assert the exact
`BoundaryError` message at one step outside each bound. On the parent commit the annotations,
`Enforced` and the generators do not exist, so the spec files do not compile.

## Rejected
- A compiler change that reads the annotations: macros cover the prototype, and the compiler lead
  asked that strictness checks stay off the build path (they go to amber-lsp lint next).
- Keeping the guards hand-written and generating only the specs: the guard would still be a second
  copy of the bound.
- A new shard: the Mac Studio, where open-source specs run, admits Amber but not a new repository.

## What would change it
The annotations moving into the fork's std as top-level names, which replaces this record's names;
or a measurement showing the wrappers cost a hot path more than its allocation or time budget.
