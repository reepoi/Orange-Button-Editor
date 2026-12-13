# Two files, one list of edits

## What a diff is {#idea}

The diff turns one taxonomy (the base) into another (the target) as a list
of ordinary edits, the same edits a person makes by hand. Both files are
imported into their own databases and compared row by row, matched by schema
name, since ids differ between imports. The Changes view (deck 07) diffs a
workspace against the file it was opened from.

@code core/src/taxonomy/diff.cljs:1-7

## Snapshots keyed by name {#snapshot}

`snapshot` reads each table into a map keyed by names: a reference by
(parent, relation, child), an option by (schema, field, const). Comparing two
snapshots is then comparing maps.

@code core/src/taxonomy/diff.cljs::snapshot
@code core/src/taxonomy/diff.cljs::changed

## Spotting renames {#renames}

A schema deleted from the base and one created in the target that match in
everything but the name (kind, text, own rows, with references to itself
written as `@self`) are a rename, when the match is one to one. The base is
then renamed in memory before the rows are compared, so a rename is one edit
and the references to it follow.

@code core/src/taxonomy/diff.cljs::signature
@code core/src/taxonomy/diff.cljs::find-renames
@code core/src/taxonomy/diff.cljs::rename-in

## The edits, in applying order {#diff}

Creates and renames come first, so the names exist; then row changes and
added references; then removed references; then deletes. A schema whose kind
changed is deleted first and created again. Removing an option also removes
its constraints, so those are not listed twice.

@code core/src/taxonomy/diff.cljs::diff

## Applying a diff {#apply}

All of a diff, or what is left of it, is applied as one Compound edit (deck
02): one transaction, checks on the finished result, one undo.

@code core/src/taxonomy/diff.cljs::apply-diff!

# Taking edits out

## What depends on what {#dependencies}

To take one edit out of a diff, the edits that need it must go too. An edit
depends on the create or rename that gives a schema it names its name, a
create on the delete that frees its name, an option on the property it
enumerates, a constraint on its option and the properties it involves, and
removing a property on removing the options and constraints that use it.

@code core/src/taxonomy/diff.cljs::schemas-named
@code core/src/taxonomy/diff.cljs::dependencies

## Dropping with dependents {#drop}

`drop-edits` grows the set of dropped indexes until nothing more depends on
it. The Elm side has the same closure (`withDependents`, deck 07) to
highlight what will go before you confirm.

@code core/src/taxonomy/diff.cljs::drop-edits

# The change log

## Sentences, not edits {#changelog}

The change log groups edits into sentences for a pull request: "Adds A and B
elements", "Device: adds members A and B; removes member C", "Updates the
description of Mass". Names are sorted and listed as "A, B and C"; one name
takes the singular noun. A new schema's own references, primitives and
options are part of its "Adds" sentence, not listed again.

@code core/src/taxonomy/changelog.cljs::change-log
@code core/src/taxonomy/changelog.cljs::clause
@code core/src/taxonomy/changelog.cljs::relation-words

# Tests

## Diff properties {#tests}

The central property: for random base and target files, applying
diff(base, target) to the base gives the target's exact bytes, and one undo
takes it back. Another drops random edits with their dependents and checks
that what is left applies, or is refused by a rule with a reason.

<!-- at core/test/taxonomy/diff_test.cljs from "(test \"property: applying diff" until "(test \"property: dropping" -->
@code core/test/taxonomy/diff_test.cljs:56-77
<!-- at core/test/taxonomy/diff_test.cljs from "(test \"property: dropping" until "(test \"the change log" -->
@code core/test/taxonomy/diff_test.cljs:79-114
<!-- at core/test/taxonomy/diff_test.cljs from "(test \"the change log" until "\u0000" -->
@code core/test/taxonomy/diff_test.cljs:116-146
