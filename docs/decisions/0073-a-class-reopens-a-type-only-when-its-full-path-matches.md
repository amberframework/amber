# 0073. A class alone in a version region reopens a type only when its full path matches

Date: 2026-12-17. Pull request: #2271. Issue: #2270.

## What was chosen
`scripts/check_floor_build_reach.rb` indexes every type and namespace definition, in `src/`, in `lib/*/src` and in the compiler's `CRYSTAL_PATH` folders, by its full path (`full_paths_in`): the written name inside the namespaces whose definition lines enclose it by indentation, each namespace closed at the `end` indented like it or at the next definition line indented as little or less. A `class` or `struct` alone in its region is refused as a reopening only when another definition has the same full path. `class Config` in `module Amber` is `Amber::Config`, so `Crystal::Config` in the standard library no longer refuses it.

## Why
Since #2238 the index covers the standard library, 1,646 files and 1,702 type names, matched by the last segment only. A new `Amber::Config` or `Amber::Result` was refused against the compiler's own types, and the message named a compiler file. Crystal defines `class Config` inside `module Amber` as `Amber::Config`, and `class HTTP::Request` there as `Amber::HTTP::Request`: the first segment of a written path is looked up in the enclosing namespace only.

## Evidence
- crystal-alpha 1.22.3 (laptop, unverified): with `module Top` defined at the top level, `class Top::Inner` inside `module Outer` defines `Outer::Top::Inner`; `class HTTP::Request` inside `module Amber` defines `Amber::HTTP::Request` and leaves the standard library's `HTTP::Request` without its methods.
- `scripts/check_floor_build_reach_test.rb`: `class Config`, `class HTTP::Request` and `struct Time` inside `module Amber` keep their plants beside a standard library that defines `Crystal::Config`, `HTTP::Request` and `Time`; a top-level `struct Time` region and a `class Crystal::Config` region are refused, naming the file and line; a top-level `class Server` keeps its plant beside `Web::Server`, and a `class Server` region inside `module Web` is refused.

## Rejected
- Matching by the last segment (before this change): it refuses new types whose short name the standard library uses.
- Deriving the path by parsing every `end`: the formatter's indentation gives the same answer for formatted code at far less cost, and the check fails closed when it reads a path wrongly (below).

## What would change it
- Code in `src/` that `crystal tool format` does not lay out, or a namespace opened inside a macro body, where indentation no longer shows nesting.

## Cost
- A path read wrongly can only leave a reopening planted. The rename then makes a new type that no use names, so the plant reads MISSED and CI fails: the check stays closed, with a less direct message.
