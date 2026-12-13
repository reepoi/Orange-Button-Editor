# What an edit is

## Edits are data {#shapes}

An edit is the JSON form of one Elm `Edit` value, tagged by constructor. The
namespace docstring lists every shape. Edits name schemas by id or by name;
names are resolved when the edit runs, because a diff creates schemas that
have no id yet. Nothing builds SQL from strings: each tag maps to fixed,
parameterised statements.

@code core/src/taxonomy/edit.cljs:1-27
@code core/src/taxonomy/edit.cljs::resolve-names

## Each edit returns its inverse {#inverse}

`apply-edit!` runs one edit and returns three things: the edit that undoes it,
the edit as applied (with resolved ids), and the ids of the schemas it
touched, for the checks. The inverse is read from the rows before they
change, so undo needs no snapshot.

@code core/src/taxonomy/edit.cljs::apply-edit!
@code core/src/taxonomy/edit.cljs::upsert-option!

## Deleting brings everything back {#delete}

A delete's inverse must restore the schema, its own references, the
references other schemas had to it, its primitives, options and their
constraints, and any unmodelled keys. `delete-inverse` gathers them into one
Compound edit. A `CreateSchema` in an inverse carries the old id, so the
restored rows are the same rows.

@code core/src/taxonomy/edit.cljs::delete-inverse
@code core/src/taxonomy/edit.cljs::create!

## Validating before writing {#validate}

Some mistakes are caught before any SQL runs, with a message a person can act
on. A pattern must compile as a JavaScript regular expression, because the
checks run every pattern and one bad pattern would make every check fail.

@code core/src/taxonomy/edit.cljs::valid-pattern!
@code core/src/taxonomy/edit.cljs::upsert-property!

# Applying, checking, undoing

## One transaction per edit {#run-checked}

`run-checked!` applies an edit inside a transaction and runs the hard checks
over the schemas it touched (and everything below them in lineage). A hard
problem rolls the whole edit back, so a workspace never holds a state that
breaks a rule. Warnings (soft rules) go back with the result.

@code core/src/taxonomy/edit.cljs::run-checked!

## The edit log {#log}

`apply!` records each edit with its inverse in `edit_log`. Undo applies the
last inverse and marks the row undone; redo applies the edit again. A new
edit drops the undone rows, as in any editor. Undo and redo go through the
same checks, so they can be refused too (they are not, in practice, since
they return to a state that passed).

@code core/src/taxonomy/edit.cljs::apply!
@code core/src/taxonomy/edit.cljs::undo!
@code core/src/taxonomy/edit.cljs::redo!

## Compound edits {#compound}

A Compound edit applies a list as one: one transaction, one check at the end,
one entry in the log. The diff uses it, so the checks see only the finished
result, not the incomplete states in between.

@code core/src/taxonomy/edit.cljs::compound!
@code core/src/taxonomy/edit.cljs::compound

# Tests

## Every constructor, and random sequences {#tests}

One test applies every kind of edit to the real taxonomy, checks that the
export round-trips, and undoes them all back to the starting rows. A property
applies random sequences of edits and checks that undoing all of them
restores the start and redoing them restores the end. Another checks that a
rejected edit changes nothing and says what is wrong.

<!-- at core/test/taxonomy/edit_test.cljs from "(test \"a rejected edit" until "(test \"property: undoing" -->
@code core/test/taxonomy/edit_test.cljs:111-136
<!-- at core/test/taxonomy/edit_test.cljs from "(test \"property: undoing" until "\u0000" -->
@code core/test/taxonomy/edit_test.cljs:138-157

## Fixtures shared with Elm {#fixtures}

`edits.json` holds one edit of each kind. The core applies them in order and
undoes them all, which must give the file back byte for byte; the Elm tests
check that `Edit.encode` produces each one exactly (deck 06). So the two
sides cannot drift apart on an edit's shape.

@code core/test/fixtures/edits.json
@code core/test/taxonomy/fixtures_test.cljs
