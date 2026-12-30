# Two files, one list of edits

## What a diff is {#idea}

<!-- at core/src/taxonomy/diff.cljs from "(ns taxonomy.diff" until ";; Each database" -->
@code core/src/taxonomy/diff.cljs:1-7

The diff turns one taxonomy (the base) into another (the target) as a list
of ordinary edits, the same edits a person makes by hand. Both files are
imported into their own databases and compared row by row, matched by schema
name, since ids differ between imports. The Changes view (deck 07) diffs a
workspace against the file it was opened from. Only schemas are compared:
`info`, `paths` and `servers` are not, since the editor does not edit them.

## Snapshots keyed by name {#snapshot}

@code core/src/taxonomy/diff.cljs::snapshot

`snapshot` reads each table into a map keyed by names: a reference by
(parent, relation, child), an enumeration constant by (schema, field, const).

@code core/src/taxonomy/diff.cljs::changed

Comparing two snapshots is then comparing maps.

## Spotting renames {#renames}

A schema deleted from the base and one created in the target that match in
everything but the name are a rename, when the match is one to one.

@code core/src/taxonomy/diff.cljs::signature

What must match: kind, text and own rows, with references to itself written
as `@self`.

@code core/src/taxonomy/diff.cljs::find-renames

Only one-to-one matches count.

@code core/src/taxonomy/diff.cljs::rename-in

The base is then renamed in memory before the rows are compared, so a rename
is one edit and the references to it follow.

## The edits, in applying order {#diff}

@code core/src/taxonomy/diff.cljs::diff

Creates and renames come first, so the names exist; then text and added
references; then primitives added or changed; then constraints, constants and
primitives removed; then constants and constraints added or changed; then
removed references; then deletes. A schema whose kind changed is deleted first
and created again. Removing a primitive also removes its constants, and
removing a constant its constraints, so those are not listed twice.

## Applying a diff {#apply}

@code core/src/taxonomy/diff.cljs::apply-diff!

All of a diff, or what is left of it, is applied as one Compound edit (deck
02): one transaction, checks on the finished result, one undo.

# Taking edits out

## What depends on what {#dependencies}

To take one edit out of a diff, the edits that need it must go too.

@code core/src/taxonomy/diff.cljs::schemas-named

An edit depends on the create or rename that gives a schema it names its
name; `schemas-named` lists the names an edit uses.

@code core/src/taxonomy/diff.cljs::dependencies

Also: a create on the delete that frees its name, an enumeration constant on the property
it enumerates, a constraint on its constant and the properties it involves, and
removing a property on removing the enumeration constants and constraints that use it.

## Dropping with dependents {#drop}

@code core/src/taxonomy/diff.cljs::drop-edits

`drop-edits` grows the set of dropped indexes until nothing more depends on
it. The Elm side has the same closure (`withDependents`, deck 07) to
highlight what will go before you confirm.

# The change log

## Sentences, not edits {#changelog}

@code core/src/taxonomy/changelog.cljs::change-log

The change log groups edits into sentences for a pull request: "Adds A and B
elements", "Device: adds members A and B; removes member C", "Updates the
description of Mass".

@code core/src/taxonomy/changelog.cljs::clause

Names are sorted and listed as "A, B and C"; one name takes the singular
noun. Deprecations get their own sentence, "Deprecates A and B", even for a
new schema. A new schema's own references, primitives and enumeration constants are part of its
"Adds" sentence, not listed again.

@code core/src/taxonomy/changelog.cljs::relation-words

The words for each relation.

# Tests

## Diff properties {#tests}

<!-- at core/test/taxonomy/diff_test.cljs from "(test \"property: applying diff" until "(test \"property: dropping" -->
@code core/test/taxonomy/diff_test.cljs:56-77

The central property: for random base and target files, applying
diff(base, target) to the base gives the target's exact bytes, and one undo
takes it back.

<!-- at core/test/taxonomy/diff_test.cljs from "(test \"property: dropping" until "(test \"the change log" -->
@code core/test/taxonomy/diff_test.cljs:79-114

Dropping random edits with their dependents leaves a diff that applies, or is
refused by a rule with a reason.

<!-- at core/test/taxonomy/diff_test.cljs from "(test \"the change log" until "\u0000" -->
@code core/test/taxonomy/diff_test.cljs:116-149

The change log's sentences, for a known diff.
