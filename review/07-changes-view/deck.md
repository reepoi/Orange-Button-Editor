# What changed since opening

## Changes are a diff {#idea}

The Changes view does not keep its own record of what you did: it diffs the
workspace against the file it was opened from (deck 03). So it shows the net
change (an edit undone by hand does not appear), in the same edits a pull
request would carry, and it can never drift from the database.

@code bridge/bridge.cljs::changes

## The base, imported once {#base}

The bridge keeps the text each workspace was opened from. The first time the
changes are asked for, it imports that text again as the base and keeps it;
a diff of the whole taxonomy then takes about 100 ms. Closing the workspace
closes its base too.

@code bridge/bridge.cljs::base-of
@code bridge/bridge.cljs::workspaces

## After every edit {#after-edit}

The app asks for the changes after every edit, undo and redo, so the counts
and markers are always current. The answer also names the schemas changed,
by their names after the edits (a deleted schema is not listed, since there
is nothing to show).

<!-- at src/Main.elm requestChanges -->
@code src/Main.elm:574-581
<!-- at src/Main.elm respond/PChanges#2 -->
@code src/Main.elm:1765-1798

# Showing them

## Markers and the changed filter {#markers}

Changed schemas get an orange dot in the list, the workspace's tab gets a dot
while there are changes, and the `changed` search filter lists them. The
filter binds the names as JSON text for `json_each`, since SQLite binds only
text, numbers and blobs.

<!-- at src/Search.elm clause -->
@code src/Search.elm:367-405
<!-- at src/Search.elm jsonText -->
@code src/Search.elm:361-364
<!-- at src/Main.elm listRow -->
@code src/Main.elm:2353-2392

## The view {#view}

`view=changes` in the URL opens the view in the right panel, so Back closes
it. It shows the change log, Copy as Markdown (for a pull request
description), and the edits in words, each with Take back.

<!-- at src/Main.elm changesView -->
@code src/Main.elm:3663-3739
<!-- at src/Main.elm describeEdit -->
@code src/Main.elm:3742-3810
<!-- at src/Main.elm update/CopyLog -->
@code src/Main.elm:1330-1338

# Taking edits back

## What goes with an edit {#dependents}

Taking back an edit also takes back every edit that depends on it: taking
back the create of `TestPower` takes back its item types and the member that
refers to it. The view highlights them all and asks first, with the same
closure the core uses (`drop-edits`, deck 03).

<!-- at src/Main.elm withDependents -->
@code src/Main.elm:584-605
<!-- at src/Main.elm update/AskRevert -->
@code src/Main.elm:1305-1311

## Reverting is one edit {#revert}

`revert!` builds the goal (the source with the other changes applied), then
applies the diff from the workspace to the goal as one Compound edit. So Undo
brings everything back in one step. The request carries how many edits the
list showed; if the diff no longer has that many, the indexes may point at
other edits, so it refuses and asks you to look again.

<!-- at src/Main.elm update/ConfirmRevert -->
@code src/Main.elm:1316-1328

# Tests

## In the browser {#tests}

`changes.spec.mjs` makes changes, checks the markers and the filter, the log
and the clipboard, takes back a create with its dependents, and undoes that.

@code e2e/changes.spec.mjs
