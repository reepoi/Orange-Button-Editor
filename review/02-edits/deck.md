# What an edit is

## Edits are data {#shapes}

<!-- at core/src/taxonomy/edit.cljs from "(ns taxonomy.edit" until "(defn- fail!" -->
@code core/src/taxonomy/edit.cljs:1-31

An edit is the JSON form of one Elm `Edit` value, tagged by constructor. The
namespace docstring lists every shape. Nothing builds SQL from strings: each
tag maps to fixed, parameterised statements.

@code core/src/taxonomy/edit.cljs::resolve-names

Edits name schemas by id or by name; names are resolved when the edit runs,
because a diff creates schemas that have no id yet.

## Each edit returns its inverse {#inverse}

@code core/src/taxonomy/edit.cljs::apply-edit!

`apply-edit!` runs one edit and returns three things: the edit that undoes it,
the edit as applied (with resolved ids), and the ids of the schemas it
touched, for the checks.

@code core/src/taxonomy/edit.cljs::upsert-enum-const!

The inverse is read from the rows before they change, so undo needs no
snapshot. Here, the enumeration constant as it was, or a delete if it is new.

## Deleting brings everything back {#delete}

@code core/src/taxonomy/edit.cljs::delete-inverse

A delete's inverse must restore the schema, its own references, the
references other schemas had to it, its primitives, and its enumeration
constants with their constraints. `delete-inverse` gathers them into one
Compound edit.

@code core/src/taxonomy/edit.cljs::create!

A `CreateSchema` in an inverse carries the old id, so the restored rows are
the same rows.

## Removing a primitive {#remove-primitive}

@code core/src/taxonomy/edit.cljs::remove-property!

Removing a primitive also removes its enumeration constants, their
constraints, and the constraints other constants put on it: none of them
means anything without it. Take Value off an item type whose Unit `LEI`
requires a pattern of Value, and that pattern goes too. It stays if a composed
item type still declares Value, since it then constrains that one. The
inverse is one Compound that restores them all.

## Validating before writing {#validate}

Some mistakes are caught before any SQL runs, with a message a person can act
on.

@code core/src/taxonomy/edit.cljs::valid-pattern!

A pattern must compile as a JavaScript regular expression, because the checks
run every pattern and one bad pattern would make every check fail.

@code core/src/taxonomy/edit.cljs::upsert-property!

Upserting a primitive checks its pattern first.

# Applying, checking, undoing

## One transaction per edit {#run-checked}

@code core/src/taxonomy/edit.cljs::run-checked!

`run-checked!` applies an edit inside a transaction and runs the hard checks
over the schemas it touched (and everything below them in lineage). A hard
problem rolls the whole edit back, so a workspace never holds a state that
breaks a rule. Warnings (soft rules) go back with the result.

@code core/src/taxonomy/edit.cljs::refusal

A refused edit leaves nothing wrong, so the refusal says what the edited
schema would be, from each hard check's third column: "IdentifierTypeItemType
would constrain Value both by a format or pattern and by enumeration constants …". Schemas
that use it follow only for a reason of their own, said once with three of
them: "AHJID, AssemblyID, ChecklistTemplateID and 35 more, which use
IdentifierTypeItemType, would compose 2 basic item types; …".

## The edit log {#log}

@code core/src/taxonomy/edit.cljs::apply!

`apply!` records each edit with its inverse in `edit_log`. A new edit drops
the undone rows, as in any editor.

@code core/src/taxonomy/edit.cljs::undo!

Undo applies the last inverse and marks the row undone.

@code core/src/taxonomy/edit.cljs::redo!

Redo applies the edit again. Undo and redo go through the same checks, so
they can be refused too (they are not, in practice, since they return to a
state that passed).

## Compound edits {#compound}

@code core/src/taxonomy/edit.cljs::compound!

A Compound edit applies a list as one: one transaction, one check at the end,
one entry in the log. The checks see only the finished result, not the
incomplete states in between. The diff uses it, and so does the New schema
dialog: an item type with no primitive breaks a rule, so it is created
together with its first one (deck 06).

A Compound's inverse is a Compound of the inverses in reverse order.

@code core/src/taxonomy/edit.cljs::compound

`compound` builds one from a list; a list of one is just that edit.

## Switching a relation {#set-relation}

@code core/src/taxonomy/edit.cljs::set-relation!

Some changes break the rules at every step but the last: an array's items
going from one schema to any of several, or an object's variants from one of
to any of. SetRelation moves all of a schema's references of one relation to
another in one edit. The references are removed and added again, so the
triggers check their kinds and keep the lineage. The new relation must have
no references yet, so the inverse is the same move back.

<!-- at core/test/taxonomy/variants_test.cljs from "(test \"an array's items change" to "          (.close db))))" -->
@code core/test/taxonomy/variants_test.cljs:69-89

Devices, from one Device to any of DeviceModule and DeviceBattery, and back
by undo.

# Tests

## Every constructor, and random sequences {#tests}

One test applies every kind of edit to the real taxonomy, checks that the
export round-trips, and undoes them all back to the starting rows.

<!-- at core/test/taxonomy/edit_test.cljs from "(test \"a rejected edit" until "(test \"property: undoing" -->
@code core/test/taxonomy/edit_test.cljs:118-201

A rejected edit changes nothing and says what is wrong.

<!-- at core/test/taxonomy/edit_test.cljs from "(test \"property: undoing" until "\u0000" -->
@code core/test/taxonomy/edit_test.cljs:203-222

A property applies random sequences of edits and checks that undoing all of
them restores the start and redoing them restores the end.

## Fixtures shared with Elm {#fixtures}

@code core/test/fixtures/edits.json

`edits.json` holds one edit of each kind.

@code core/test/taxonomy/fixtures_test.cljs

The core applies them in order and undoes them all, which must give the file
back byte for byte; the Elm tests check that `Edit.encode` produces each one
exactly (deck 06). So the two sides cannot drift apart on an edit's shape.
