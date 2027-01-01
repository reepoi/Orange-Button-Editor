# Edits in Elm

## The Edit type {#edit-type}

@code src/Edit.elm::Edit

Elm has its own `Edit` type, one constructor per core edit, naming schemas by name (the core resolves names, deck 02).
The app never builds SQL for a change: it builds an `Edit`.

@code src/Edit.elm::encode

`encode` writes the tagged JSON the core reads.

## Kept in step with the core {#fixtures}

`edits.json` holds one edit of each kind, written as JSON.
The core applies them (deck 02).

@code scripts/elm_fixtures.cljs

elm-test cannot read files, so a script embeds the JSON in a generated module first (`npm test` runs it).

@code tests/EditTest.elm::suite

The Elm tests check that `Edit.encode` produces exactly that JSON for the matching Elm value.

## Sending an edit {#apply}

@code src/Model.elm::After

An `After` says what to do when the edit goes in (clear a draft, close a dialog, select a new schema) or where to show why it did not (under a field, in a dialog, in the picker).
It keeps that decision next to the place that made the edit.

@code src/Requests.elm::applyEdit

`applyEdit` sends `Apply` with its `After`.

## When it goes in, or does not {#applied}

@code src/Answers.elm::applied

`applied` takes the workspace's new problems and undo/redo counts from the answer, then does what the `After` says and refreshes the screen in place (deck 00).

@code src/Answers.elm::rejected

`rejected` puts the reason where the `After` says.

@code bridge/bridge.cljs::friendly

The bridge turns SQLite's few common errors into plain sentences first.

# Editing in place

## Edit mode {#edit-mode}

@code src/Update/Editor.elm::update.ToggleEditing

Reading is the default; the Edit button turns on the editing controls on the same page, so nothing moves when you start editing.
Editing happens in Details, so Edit opens that tab.

@code src/Requests.elm::isSaving

While a file is being saved it can be read and not edited, so the Edit button and every editing control are gone until the save is done.
The bridge refuses an edit then too (deck 00).

@code src/View/Schema.elm::headerView

The header, in both modes.
Editing, the description and usage tips are edited where they are read (`inPlaceField`), and Deprecated joins Rename and Delete in the title row, so the tabs move down a line at most.

## Drafts {#drafts}

@code src/Model.elm::Field

A text field keeps what you type as a draft, keyed by `Field`.

@code src/Model.elm::Draft

A draft holds the text and, after a rejected edit, the reason.
Drafts are part of the schema's page (`SchemaPage`), so choosing another schema drops them: a rejected draft does not follow you to the next form.

@code src/View/Fields.elm::textField

The field applies the draft when it loses focus.
A rejected edit keeps the text, outlined, with a Revert button and the reason beside it, clamped to three lines; Escape reverts too.

@code src/Update/Editor.elm::update.CommitDraft

Committing builds the field's edit.

@code src/Requests.elm::settle

A draft whose edit went in stays on screen until the schema has reloaded, so the old value never flashes between; it goes then, unless typed over since.

@code src/Fields.elm::fieldEdit

`fieldEdit` gives a field's current value and the edit that would set it, so every field works the same way.

## Adding a reference {#picker}

@code src/Update/Editor.elm::update.OpenPicker

"+ Add a member" (or an item type, or array items) opens a picker.

@code src/Suggest.elm::suggest

Each change of the text asks for suggestions.

@code core/src/taxonomy/queries.cljs::queries

`Suggestions` offers only the schemas `allowed_reference` permits for this parent and relation, names starting with what you type first, a page of 50 at a time.
A page starts after the (later, name) the last one ended with, so the order holds across pages.

@code src/View/Parts.elm::suggestionBox

The picker's list, and the New schema dialog's, scroll inside a box of at most 280 pixels; near its end the next page loads.
elm-ui gives a column's children `min-height: min-content`, which beats a maximum height, so the box sets its own height in CSS.

@code src/Suggest.elm::moreSuggestions

The next page asks from the cursor the last one left.
The cursor is cleared while it loads, so a scroll does not ask twice.

@code src/Suggest.elm::suggestionsArrived

A first page replaces the list; a later one extends it.
A full page means there may be more.

@code src/View/Parts.elm::pickerView

The picker.

## Removing a reference {#remove}

@code src/View/Schema.elm::referenceAction

Remove appears only on a schema's own references; an inherited one is removed on the schema it comes from, which its "from" link names.
In a table, Remove shows while its row is hovered (`rowAction`, index.html), where there is hover.

## Items and variants {#relations}

@code src/View/Schema.elm::itemsAreChoice

An array's items are all, one or any of a list of schemas.
Choosing applies a SetRelation edit, which moves every item at once (deck 02).
One schema is all of a list of one, so the first choice reads "one schema" until there are two.

@code src/View/Schema.elm::variantsSection

An object's variants: a value is also exactly one (`oneOf`) or at least one (`anyOf`) of these objects, its own and those it inherits.
With none of its own, either relation can start the list; then "Make it any of" or "Make it one of" switches.
The picker offers only objects, and the rules refuse a variant that leads back to the object; the picker shows why.

@code src/Dialogs.elm::newRelation

In the New schema dialog an array gets the same choice.

# Dialogs

## Rename, delete, new {#dialogs}

@code src/Model.elm::Dialog

What every dialog has is kept once: how sending its form is going, and why it was last refused.

@code src/Model.elm::DialogBody

All but signing in are about a tab, which is named here, so each dialog's own form holds only what it asks.

@code src/Update/Dialog.elm::update.OpenRename

Rename and Delete show who uses the schema first, since a rename changes every reference and a delete removes them.

@code src/View/Parts.elm::quietButton

Delete… sits beside Rename… as red text without a border, so the action that removes is the one that stands out least until it is wanted.

@code src/Update/Dialog.elm::update.ConfirmDialog

Confirming builds the edit.
If it is refused, the reason shows inside the dialog, which stays open.

@code src/View/Dialog.elm::dialogBody

New schema asks for a kind and a name and lets you pick what it is made of: the item types an element or item type composes, an object's parents, an array's items.
The dialog has `role="dialog"`.

@code src/Fields.elm::firstPrimitive

An item type cannot have neither a primitive nor an item type it composes (deck 01), so one that composes none picks its first primitive here.
The two are created as one Compound edit (deck 02), so one Undo takes both back.

@code src/Update/Dialog.elm::update.NewAddChild

A pick leaves the search text as it is, so several of a kind can be picked in turn; a chosen suggestion says so, and a second click takes it out.
Each pick shows as a chip whose × (`closeMark`) is grey, darkening on hover, as every × in the app is: the mark says remove without colour.

## Enumeration constants with their titles {#enumeration}

@code src/View/Primitive.elm::enumerationEditor

An item type adds constants only to a primitive it declares itself; for an inherited one the page says to declare it first (deck 08).
A new constant of a field that something in the lineage already enumerates comes from the narrowest inherited set, with its title and description: only those are compatible.

@code src/Fields.elm::parseConst

Otherwise any value of the field's type can be typed, and `parseConst` reads it as that type.

# Undo and leaving

## Undo and redo {#history}

@code src/Update/Editor.elm::update.Undo

Undo and Redo go through the same path as an edit, so the screen refreshes the same way.

@code src/View.elm::historyButton

The top bar's buttons show how many steps there are.
They appear with the first edit, beside Save to GitHub…, since all three are about the edits made; before then they would say nothing (`topBar`).
They are off while the file is being saved.

## Unsaved work {#unsaved}

@code bridge/workspace.cljs::unsaved?

Workspaces live only in the page.

@code bridge/main.cljs::window.addEventListener.beforeunload

While any workspace has changes not saved to GitHub, the browser asks before leaving.
(The dot on a workspace's tab is the Changes view's: it counts the same unsaved changes, deck 07.)

# Tests

## Editing in the browser {#tests}

@code e2e/edit.spec.mjs

`edit.spec.mjs` edits a description, undoes it, adds and removes a member, checks that the picker offers only allowed kinds, renames with a bad and a good name, creates schemas (and is refused when an element would compose two basic item types), retitles an enumeration constant, deletes, and exports.
