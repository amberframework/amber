# 0084. A subclass schema starts with its parent's declarations

Date: 2026-12-23.

## What was chosen

A schema that inherits from another schema starts with a copy of everything its parent declares, at every depth. What it declares itself is added. A field that it declares again takes the place of the parent's: the `required` flag, the options, the nested schema and the place in a conditional group or source block all come from the subclass.

The parent's `validate` and `validates` blocks, `requires_together` and `requires_one_of` stay in force next to a field that is declared again. The subclass's content types are added to the parent's. The parent and its other subclasses never change.

The copy is made where the subclass is defined. A parent that is reopened later changes only the subclasses defined after that.

## Why

The subclass inherited the typed getters of its parent and none of its checks. It compiled and accepted a body that its parent refuses, unknown keys included. A check that is missing without a word is worse than one that is too strict, so whatever is unclear stays in force: a validator can cover more than the field that was declared again.

A copy keeps the parent safe from its subclasses. One shared list would let a subclass's field appear in the parent. A lookup in the parent on every request would let a reopened parent change a contract that is already in use, and it would have to repeat the rule for replaced fields each time.

The declarations of a class are held by a constant of that class. A class variable in a method of the parent belongs to the subclass when `super` calls it, so the subclass could not read its parent's. Naming the parent in a macro would find the wrong class when a nested one has the same name.

The constant, the class that it holds (`Amber::Schema::DeclaredBySchema`) and the class methods that read it have long names on purpose. A schema body finds a name of its ancestors before one of the application, so a short name such as `Declarations` would hide an application's own class.

## Evidence

`spec/amber/schema/definition_spec.cr` ("A schema that inherits from another schema") holds each kind of declaration, inherited, added and replaced, three levels, two subclasses of one parent, and a parent that is reopened. `spec/amber/schema/open_api_spec.cr` holds the generated document.

## Rejected

- One list shared by the parent and its subclasses: a field of a subclass would appear in the parent.
- A lookup in the parent on every request: a parent that is reopened later would change a contract already in use.
- A field declared again that stands next to the parent's: the subclass could never make a required field optional.
- Dropping the parent's validators when one of their fields is declared again: a validator can cover other fields too.

## What would change it

Revisit if an application needs a subclass that leaves out one of its parent's validators, groups or content types.
