# Edits in Elm

## The Edit type {#edit-type}

Elm has its own `Edit` type, one constructor per core edit, naming schemas by
name (the core resolves names, deck 02). `encode` writes the tagged JSON the
core reads. The app never builds SQL for a change: it builds an `Edit`.

<!-- at src/Edit.elm Edit -->
@code src/Edit.elm:62-75
<!-- at src/Edit.elm encode -->
@code src/Edit.elm:134-210

## Kept in step with the core {#fixtures}

`edits.json` holds one edit of each kind, written as JSON. The core applies
them (deck 02); the Elm tests check that `Edit.encode` produces exactly that
JSON for the matching Elm value. elm-test cannot read files, so a script
embeds the JSON in a generated module first (`npm test` runs it).

@code scripts/elm_fixtures.cljs
<!-- at tests/EditTest.elm from "suite : Test" until "\u0000" -->
@code tests/EditTest.elm:100-114

## Sending an edit {#apply}

`applyEdit` sends `Apply` with an `After`: what to do when the edit goes in
(clear a draft, close a dialog, select a new schema) or where to show why it
did not (under a field, in a dialog, in the picker). `After` keeps that
decision next to the place that made the edit.

<!-- at src/Main.elm After -->
@code src/Main.elm:91-101
<!-- at src/Main.elm applyEdit -->
@code src/Main.elm:608-615

## When it goes in, or does not {#applied}

`applied` takes the workspace's new problems and undo/redo counts from the
answer, then does what the `After` says and refreshes the screen in place
(deck 00). `rejected` puts the reason where the `After` says. The bridge
turns SQLite's few common errors into plain sentences first.

<!-- at src/Main.elm applied -->
@code src/Main.elm:1549-1609
<!-- at src/Main.elm rejected -->
@code src/Main.elm:1500-1546
@code bridge/bridge.cljs::edit-result

# Editing in place

## Edit mode {#edit-mode}

Reading is the default; the Edit button turns on the editing controls on the
same page, so nothing moves when you start editing.

<!-- at src/Main.elm update/ToggleEditing -->
@code src/Main.elm:1074-1075
<!-- at src/Main.elm headerView -->
@code src/Main.elm:2462-2520

## Drafts {#drafts}

A text field keeps what you type as a draft, keyed by `Field`, and applies it
when it loses focus. A rejected edit keeps the text, outlined, with the
reason under it and a Revert button; Escape reverts too. `fieldEdit` gives a
field's current value and the edit that would set it, so every field works
the same way.

<!-- at src/Main.elm Field -->
@code src/Main.elm:118-126
<!-- at src/Main.elm Draft -->
@code src/Main.elm:110-115
<!-- at src/Main.elm textField -->
@code src/Main.elm:2545-2582
<!-- at src/Main.elm update/CommitDraft -->
@code src/Main.elm:1080-1095
<!-- at src/Main.elm fieldEdit -->
@code src/Main.elm:1410-1458

## Adding a reference {#picker}

"+ Add a member" (or an item type, or array items) opens a picker that offers
only the schemas `allowed_reference` permits for this parent and relation,
names starting with what you type first.

<!-- at src/Main.elm update/OpenPicker -->
@code src/Main.elm:1178-1184
<!-- at src/Main.elm suggest -->
@code src/Main.elm:618-634
<!-- at src/Taxonomy.elm suggestSql -->
@code src/Taxonomy.elm:88-93
<!-- at src/Main.elm pickerView -->
@code src/Main.elm:2702-2733

## Removing a reference {#remove}

Remove appears only on a schema's own references; an inherited one is
removed on the schema it comes from, which the row names.

<!-- at src/Main.elm referenceAction -->
@code src/Main.elm:2663-2680

# Dialogs

## Rename, delete, new {#dialogs}

Rename and Delete show who uses the schema first, since a rename changes
every reference and a delete removes them. New schema asks for a kind and a
name and, for an element or item type, lets you pick the item types it
composes. The dialog has `role="dialog"`, and errors show inside it.

<!-- at src/Main.elm Dialog -->
@code src/Main.elm:177-180
<!-- at src/Main.elm openDialog -->
@code src/Main.elm:1351-1358
<!-- at src/Main.elm update/ConfirmDialog -->
@code src/Main.elm:1272-1297
<!-- at src/Main.elm dialogBody -->
@code src/Main.elm:3232-3313

## Options with their titles {#options}

A new option of a field that something in the lineage already enumerates
comes from the narrowest inherited set, with its title and description: only
those are compatible. Otherwise any value of the field's type can be typed,
and `parseConst` reads it as that type.

<!-- at src/Main.elm optionEditor -->
@code src/Main.elm:2872-2950
<!-- at src/Main.elm parseConst -->
@code src/Main.elm:1376-1402

# Undo and leaving

## Undo and redo {#history}

The top bar's Undo and Redo show how many steps there are. They go through
the same path as an edit, so the screen refreshes the same way.

<!-- at src/Main.elm history -->
@code src/Main.elm:1341-1348
<!-- at src/Main.elm historyButton -->
@code src/Main.elm:2074-2080

## Unsaved work {#unsaved}

Workspaces live only in the page. With any edit in effect, the browser asks
before leaving. (The dot on a workspace's tab is the Changes view's: it shows
while the workspace differs from its file, deck 07.)

@code bridge/bridge.cljs::unsaved?
@code bridge/main.cljs:6-7

# Tests

## Editing in the browser {#tests}

`edit.spec.mjs` edits a description, undoes it, adds and removes a member,
checks that the picker offers only allowed kinds, renames with a bad and a
good name, creates schemas (and is refused when an element would compose two
basic item types), retitles an option, deletes, and exports.

@code e2e/edit.spec.mjs
