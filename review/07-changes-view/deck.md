# What changed since opening

## Changes are a diff {#idea}

@code bridge/changes.cljs::changes

The Changes view does not keep its own record of what you did: it diffs the workspace against the file it was opened from, or last saved as (deck 03).
So it shows the net change (an edit undone by hand does not appear), in the same edits a pull request would carry, and it can never drift from the database.
It compares schemas only, which are all the editor edits.

## The base, imported once {#base}

@code bridge/workspace.cljs::conn-of

The bridge keeps the text each workspace was opened from, or last saved as.
The first time the changes are asked for, it imports that text again as the base and keeps it; a diff of the whole taxonomy then takes about 100 ms.

@code bridge/workspace.cljs::measured-from

A pull request's changes are measured from where its branch left the base instead (deck 12).

@code bridge/workspace.cljs::close-all!

Closing the workspace closes its base too.

## After every edit {#after-edit}

@code src/Requests.elm::requestChanges

The app asks for the changes after every edit, undo and redo, so the counts and markers are always current.

@code src/Answers.elm::answeredInTab.PChanges

The answer updates the workspace's count and changed names, and refreshes the list if it is showing the `changed` filter.

@code bridge/changes.cljs::changed-names

The answer names the schemas changed by their names after the edits (a deleted schema is not listed, since there is nothing to show).

# Showing them

## Markers and the changed filter {#markers}

@code src/View/List.elm::listRow

Changed schemas get an orange dot in the list, and the workspace's tab gets a dot while there are changes.

@code src/Query.elm::encodeFilter.Changed

The `changed` search filter lists them: the app sends the core their names.

@code core/src/taxonomy/queries.cljs::clause

`Named` binds the names as JSON text for `json_each`, since SQLite binds only text, numbers and blobs.

## The view {#view}

@code src/View/Changes.elm::changesView

`view=changes` in the URL opens the view in the right panel, so Back closes it.
Picking a schema in the list closes it too (`update.Select`).
Above the list is Compare with (the last section): left on where the workspace was opened, it shows the change log, Copy as Markdown, and the count of edits.
The log says it for the reader; the edits in words, each with Take back on hover, are folded under "Show, to take one back" (`editsList`), and open while a take-back is asked.
A workspace with no changes still offers the view, as Compare… in the bar.

@code src/View/Changes.elm::describeEdit

Each edit in words.

@code src/Main.elm::update.CopyLog

Copy as Markdown, for a pull request description.

# Taking edits back

## What goes with an edit {#dependents}

@code src/Model.elm::Changes

Taking back an edit also takes back every edit that depends on it: taking back the create of `TestPower` takes back its item types and the member that refers to it.
The answer lists them for each edit (`neededBy`), worked out by the core with the same code that drops them (`links`, deck 03).

@code src/Main.elm::update.AskRevert

The view highlights them all and asks first.
While it asks, the list stays open even if it was folded (`editsList`), so the highlighted edits are in view.

## Reverting is one edit {#revert}

@code src/Main.elm::update.ConfirmRevert

The request carries the edits as the list showed them (`listed`).

@code bridge/changes.cljs::revert!

If the diff no longer gives the same edits, the indexes may point at other ones, so it refuses and asks you to look again.
Otherwise `revert!` builds the goal (the source with the other changes applied), then applies the diff from the workspace to the goal as one Compound edit.
So Undo brings everything back in one step.

@code src/Changed.elm::ownArrived

When a new list arrives while the view is asking, the question stays only if the list is the same.

# Comparing with another taxonomy

## Compare with {#compare-with}

@code src/View/Changes.elm::compareChooser

The view compares the workspace with its source unless you choose something else: the taxonomy repository's default branch, another open workspace, or a branch, tag or commit named in the start screen's owner, repository and ref fields (`sourceFields`), which take a pasted pull request link too.
The choice is `compare=` in the URL (`Route.sourcePath`), so Back and reload keep it.
The markers, the `changed` filter and Changes (n) still count the workspace's own changes, whatever it is compared with.

@code src/Model.elm::FormPlace

The fields are the start screen's, with their suggestions.
`InSourceForm` says which form its messages are about, the start screen's or Compare with's.

@code src/Update/SourceForm.elm::useSource

What the form names is then opened, or compared with.

@code src/Requests.elm::requestCompare

It is asked for when the comparison is shown and after every edit, like the changes.
A file from disk sends no source: it can only be compared with while it is open.

## The other side {#other}

@code bridge/changes.cljs::other-of

An open workspace is compared as it is now, edits and all.
Anything else is read and imported once and kept with the workspace until it is compared with something else; closing the workspace closes it.

@code bridge/changes.cljs::compare

The list is the diff from the workspace to the other taxonomy: the edits that would make it match.
That is a two-way diff, with no common base, so it also lists taking back this workspace's own changes that the other side lacks.

@code src/View/Changes.elm::fromTo

So the two lists run opposite ways: its own changes from its source to the workspace, a comparison from the workspace to the other side.
Each says so in a From → to line above it.
Its change log has Copy as Markdown too: a release's change log is the previous release's tag, opened, compared with main.

## Bringing edits in {#bring-in}

@code src/Main.elm::update.ToggleCompared

Here the edits are not folded under the log: ticking them is the choice to make.
Every edit starts ticked.
Unticking one unticks the edits that depend on it (`neededBy`); ticking one ticks the edits it needs (`needs`), so what is ticked always stands on its own.

@code src/Changed.elm::comparedArrived

What is unticked stays so only while the list's edits stay the same.

@code bridge/changes.cljs::bring-in!

Bring in sends the unticked indexes and the edits as they were listed.
As with Take back, it refuses if they are no longer the same.
Otherwise the kept edits go in as one Compound edit, which Undo takes back.

# Tests

## The choices made in a list {#changed-tests}

@code tests/ChangedTest.elm::suite

A choice in a list is an index, which in another list would mean another edit.
So the tests give lists that are the same, as long but different, and longer.

## In the browser {#tests}

@code e2e/changes.spec.mjs

`changes.spec.mjs` makes changes, checks the markers and the filter, the log and the clipboard, takes back a create with its dependents, and undoes that.

@code e2e/compare.spec.mjs

`compare.spec.mjs` compares the bundled file with a fake main: it unticks a create with the member that needs it, ticks the member back with the create, brings in the rest and undoes it, and reloads.
Then it compares with a branch named in the fields, copies its change log, and compares with another open workspace after editing it.
