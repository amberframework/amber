# 0071. A type plant is reached only by an error that starts outside its region

Date: 2026-12-17. Pull request: #2271. Issue: #2267.

## What was chosen
`scripts/check_floor_build_reach.rb` counts a type plant (a `record`, `alias`, `enum`, or a `class` or `struct` alone in its region) as reached only when something outside the region needs the type. Two checks hold it to that:
- When the region is read, a name defined in `src/` outside the region that stands for the type is refused, with a message naming the line, the name and the type: an `alias` whose value names the type (directly or through another such alias or macro; the value runs on while a bracket is open and after a line ending in `|`, `=`, `,` or `(`); a `macro` that names the type and writes an `alias`, called or not; a call to a macro that writes an alias (its body holds `alias` or calls such a macro), when the call names the type; a macro tag block (`{% for %}`, `{% begin %}`) that writes an alias and names the type; and a call, on a region line outside `def` bodies, to a `macro` whose body names the type (directly or through another such macro).
- The floor build runs with `--error-trace`. A type plant reads reached only when the first, outermost frame of the error's trace lies outside the outermost macro tag that holds its region (`Target#macro_block`). An output that names the type but has no trace frame reads MISSED too. When the trace starts inside it, the plant reads `MISSED ... (the first error starts in the region's own code at <file:line>; only a use from outside counts)`.

## Why
The plant renames the type inside its region, so the planted build should fail only on a use from outside. #2267 showed three ways the region's own code can fail it instead, so the plant reads reached while nothing outside uses the type: a macro defined outside and called in the region, an alias defined outside (the compiler resolves an alias on every build, used or not), and a type created by a standard-library macro. Text alone cannot follow every such path: a method defined outside and called from a class variable in the region, or a top-level call in the region whose method body names the type. The compiler's trace can. Every planted build that fails in the region's own code has a first frame at the region's macro tag, because the region is a macro expansion. The aliases stay a text check because their error names only the alias line, outside the region.

## Evidence
Planted sources built with `crystal build --no-codegen --error-trace` on Crystal 1.20.0 (m4-mini-01) and crystal-alpha 1.22.3 with the condition swapped to `{% if true %}` (laptop) gave the same first frame and last line (unverified: ran on our Macs). The sources and those lines are `TRACE_SOURCES` and `TRACES` in `scripts/check_floor_build_reach_test.rb`:
- reached (first frame outside the region's tag): an outside `Store.new` (`src/a.cr:10:1`); a use in another region (`:5:1`, that region's tag); a region method called from outside (`:10:12`, the outside call); an outside `Amber::HTTP::Point.new(1)` (`:12:1`).
- not reached (first frame at the region's own tag): probe V1 from the review of #2238, a macro defined outside and called in the region (`:6:3`); a top-level `Holder.new` in the region (`:1:1`); a class variable set by a method defined outside (`:5:1`).
- `alias P = Point` outside the region fails the build at the alias line on both compilers even when nothing uses `P`.

## Rejected
- Text checks only: they cannot see a method body defined outside the region, or a top-level call in the region, that reaches the type.
- The trace check only: an alias's error has one frame, at the alias outside the region, so it would read reached.
- Taking the last frame (the default output, "Showing last frame"): it points at the failing use, which for a region method called from outside lies inside the region and for a macro defined outside lies at that macro.

## What would change it
- A compiler release whose `--error-trace` output no longer starts with the outermost frame as `In <file>:<line>:<column>`: the captured outputs in the test would then be recaptured and the frame reader changed.

## Cost
- A use from outside written inside the same outer macro tag as the region (`{% unless flag?(:x) %}` around both) starts its trace at that outer tag and reads MISSED. The check fails closed there: CI goes red with the reason above, and the contributor moves the use or the region out of the shared tag.
- When the region's own code fails first, the build stops there, so a real use from outside later in the program is not seen until the region's code is fixed.
