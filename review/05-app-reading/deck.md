# Opening a file

## Each tab loads its own file {#open}

@code src/Main.elm::update.OpenBundled

Opening the bundled file only goes to its URL, as a click on a branch or a pull request does (deck 12).
The route then opens the tab.

@code src/Requests.elm::show

When the route names a source that has no tab yet, `show` adds the tab and starts loading its file.
So a click, a pasted link and Back all open a file the same way.

@code src/Requests.elm::openTab

`openTab` adds the tab and sends `Open` with where the text comes from; the bridge imports it (deck 01).
It does not touch what is on screen: a slow branch can load in its tab while you work in another.

@code src/Model.elm::TabFile

A tab's file is loading, could not open, or is open as a `Workspace`.

@code src/Main.elm::update.FileRead

Any YAML file opens from disk through elm/file, into its own workspace (`local-1`, `local-2`...).
A file read from disk lives only in this page: after a reload its tab says to open it again.

@code bridge/source.cljs::read-source

The bridge fetches the bundled file, asks GitHub for a branch or a pull request, or takes the text Elm read from disk.

## Loading and failing {#opening}

@code src/View.elm::failedView

A tab that is still loading says so.
One that failed gives the reason and Try again, which loads into the same tab; a file from disk cannot be read again, so its tab offers Open a file… instead.

@code bridge/workspace.cljs::opening

A tab can be closed while its file loads, and the same file opened again before the first answer comes.
The bridge remembers which request is loading each file, and discards what any other request loaded.

## The tabs {#tabs}

@code src/View.elm::workspaceTabs

The tabs are a bar along the bottom of the window, like a spreadsheet's sheets, and a + after them goes to the start screen, where any taxonomy opens.
The bar is the page's last row, so the panels above shrink and nothing hides under it.

@code src/View.elm::workspaceTab

The tab on screen is marked.
After its title, `●` says it has changes, `…` that it is loading and `!` that it could not open.

@code src/Requests.elm::closeWorkspace

Each tab has a ×.
A workspace with changes asks first, since they live only in this browser tab; closing the open one goes to the tab after it, or the one before, or home.

## A tab keeps its place {#tab-state}

@code src/Model.elm::Workspace

The list, the schema on show with its drafts and forms, and the Changes view are each a part of the tab's workspace.
So a tab returns to the search and schema it was left on, and nothing typed in one shows in another.

@code src/Model.elm::SchemaPage

What belongs to one schema is in its `SchemaPage`, made new when another is selected, so an open form does not follow you to the next schema.

@code src/Answers.elm::answeredInTab

The answer to a request about a tab changes only that tab: an edit counts, and a save finishes, in the tab it was made in, though another is on screen.

@code e2e/tab-state.spec.mjs

`tab-state.spec.mjs` switches tabs while a request is on its way, and checks where the answer went.

## Problems from the start {#problems}

@code src/Answers.elm::openedWorkspace

`Opened` carries a full check's problems.
After every edit the answer carries the full list again, so the markers stay current.

@code src/Answers.elm::problemsByName

The app keeps them by schema name; list rows and the header show markers, and the `problems` search filter lists them.

## The overview {#overview}

@code src/View/Overview.elm::overview

With no schema chosen, the right panel sums up the file: its schemas by kind, then its problems and warnings by rule and kind.
The kinds come from one query (`Overview`), run whenever the overview shows and after every edit; the problems are the ones above, matched to their schema's kind.

@code src/View/Overview.elm::rulesTable

Every count is a search (`SearchFor`): `undescribed kind:array` lists the arrays with no description.
A rule that cannot apply to a kind, as `unused` cannot to objects or arrays, shows a dash rather than 0.

@code src/View/Overview.elm::numberTable

Figures are set right, header too, in tabular digits, so they line up.

## Fixed scales {#scales}

@code src/View/Palette.elm::ink

Colours are named, all in one module: greys from `ink` through `grey`, `faint`, `line` and `hairline` to `wash` and `white`, one blue for links, and one colour per meaning: orange for the current tab and what changed, amber for warnings, red for problems and what removes, green and purple for an open and a merged pull request.
The code boxes have their own (deck 11).

@code scripts/check_scales.mjs

`npm test` runs this first.
Spacing and padding come from 0, 2, 4, 6, 8, 12, 16, 24, 32 and 48; corner radii from 2, 4, 6 and 12; and a colour written outside `View/Palette.elm` fails it.

@code index.html

Keyboard focus is ringed in the link blue (`:focus-visible`); a click is not, so a clicked button does not look selected.
`view` turns off elm-ui's own focus style, which shows on a click too.

# The list

## Search is SQL {#search-sql}

@code src/Query.elm::Search

A search is a list of filters, sent to the core with the names of the schemas that have problems or have changed, which only the app keeps.
Deck 09 covers the search box itself.

@code core/src/taxonomy/queries.cljs::where

The core makes each filter one SQL condition, and `where` joins them with AND into a WHERE clause with parameters.

@code core/src/taxonomy/queries.cljs::clause

The condition for each filter.

@code core/src/taxonomy/queries.cljs::shows-item-types?

Item types are hidden unless the search names a kind or a containment, so drilling into an element shows its item types.

## Paging by key {#paging}

@code core/src/taxonomy/queries.cljs::queries

`ListPage` loads the list 100 rows at a time by keyset: the next rows after the last name loaded, which stays fast at any depth and cannot skip or repeat rows.

@code src/Requests.elm::loadList

The first page.
The rows and count on screen stay until it arrives, then are replaced at once and the list scrolls to the top: emptying the list at each keystroke made it flash while typing.

@code src/Requests.elm::loadMore

The next page, after the last name loaded.

@code src/Main.elm::update.ListScrolled

A scroll near the bottom loads more.
After an edit, the list reloads as many rows as it had, so it does not jump back to the top.

## A row {#row}

@code src/View/List.elm::listRow

A row leads with the name, struck through and grey when deprecated, then an orange dot when the schema changed since the file was opened (deck 07) and a red `!` when it breaks a hard rule.
The kind is a small grey label at the row's end, spelled out (`element`, `object`, `array`, `item type`), so the names, not the kinds, are what the eye scans.
Warnings show only on the schema's own page.

@code src/View/Parts.elm::kindSuffix

An object's name ends with a grey `{}` and an array's with `[]`, as in JSON, here and in the members table.
`nameWithKind` keeps the name in a span of its own, so it clips and copies as one name.

## Members in the list {#list-tree}

@code src/View/List.elm::listRows

An object or array has an arrow before its name that opens its members (an array's items) under it, a step further in.
Each opens the same way, so the list is a tree.
The arrow stops the click, so opening never selects the row.

@code src/Model.elm::ListPage

What is `open` is a set of paths from a row of the list, so the same schema can be open under one parent and closed under another.
The members load once per name, for the workspace they came from.

@code src/Main.elm::update.ToggleListMembers

Opening asks for the members unless they are loaded.

@code core/src/taxonomy/queries.cljs::queries

`Members`: an object's own and inherited members, through `lineage`, or an array's items: elements, then objects, then arrays, each by name.

@code src/Requests.elm::reloadListMembers

After an edit the open ones load again; the old rows stay until they arrive.

# A schema

## Four queries {#detail}

@code src/Requests.elm::loadDetail

Selecting a schema runs four queries at once: the header, its references, its primitives over the lineage and its enumeration constants over the lineage.
Each answer fills its part of the tab's `schema` (a `SchemaPage`) as it arrives.

@code core/src/taxonomy/queries.cljs::queries

`References` are own and inherited, with where each comes from.
`Primitives` and `EnumConsts` are over the lineage.

## The value card {#value-card}

An element's or item type's value at a glance.

@code src/Taxonomy.elm::primitives

The primitives merged over the lineage: one per prop, keeping any format or pattern, each linked to the item types that declare it.

@code src/Taxonomy.elm::effectiveEnumerations

The enumeration constants in effect, which are the narrowest set in the lineage, since the rules guarantee every other set contains it.

@code src/View/Primitive.elm::valueCard

The card itself: a one-line summary, then a table per enumeration.
In Edit mode an item type keeps the summary and gets its editor under it (deck 08).

@code src/View/Primitive.elm::valueSummary

The summary says each fact once, a part per primitive: `Value string, required · Unit one of 11 constants`.
An item type says which item types require a primitive when it does not itself ("required by PowerItemType"), and where a primitive it does not declare comes from.

@code src/View/Parts.elm::ruledTable

Tables are rows of one line each, ruled, grey while hovered; a cell too long for its column ends in an ellipsis and shows whole on hover (`oneLine`).

## Members and references {#details}

@code src/View/Schema.elm::details

The Details tab depends on the kind: an object's members, an element's or item type's value card, an array's items.
An element's item types are in the header's kind line (`kindLine`), not repeated here.
Every name links further into the taxonomy.

@code src/View/Schema.elm::membersTable

Members say what each holds (`string · 11 unit enumeration constants`, `array of Comment`).
The object's own and inherited members are one list: elements, then objects, then arrays, each by name (`kindOrder`).
An inherited one says "from System" after its name, linking to where it is edited.
One header stays while the rows scroll under it, so the table fits the window.

@code src/View/Schema.elm::memberValue

In a value, grey says a kind and ink is data: an element's value, or the names of an array's items, which open the item as a member's name opens the member.
`Taxonomy.Reference` carries the item names for that.

## Drilling, with breadcrumbs {#drill}

@code src/Main.elm::update.Drill

Clicking a member drills in: the search becomes `in:Parent`, the member is selected, and a breadcrumb remembers where you were.

@code src/Main.elm::update.GoCrumb

Clicking a crumb goes back to that step and cuts the trail there.
Back does the same, because `load` cuts the trail at the step you returned to.

@code src/View/List.elm::crumbs

The trail, drawn above the list.

# The other tabs

## Used by {#used-by}

The schemas that refer to this one, as a tree you open a level at a time.

@code src/Main.elm::update.ToggleUsers

Each level is one query, made when you open it.

@code core/src/taxonomy/queries.cljs::queries

The query is `Users`.

@code src/View/Schema.elm::usersTree

The tree.

## Example {#example}

@code src/Requests.elm::loadExample

The Example tab asks the bridge for an example two levels deep and shows it as JSON with closed nodes you can open.

@code src/Main.elm::update.OpenLevel

Open one more level, after Download, asks again with one more level (its tooltip names it); the values do not change, because each node has its own generator (deck 04).
The seed is not shown: it is in the URL.

@code src/Main.elm::update.OpenExampleAt

A click on a closed node opens only that one: its path joins the opened ones and the tab asks again.
The rest stays as it was.

@code src/Main.elm::update.Deliver

Copy (in the corner of the code box, deck 11) and Download ask for the whole example and the bridge delivers it itself, so megabytes of JSON never cross the ports.

@code bridge/deliver.cljs::download!

A download is a link to a Blob, clicked.

@code src/View/Code.elm::jsonLines

The JSON view.

## OpenAPI {#openapi}

@code src/Requests.elm::loadDefinition

The OpenAPI tab shows the schema as the file writes it, with its elements resolved (deck 11).

@code src/Main.elm::update.DeliverDefinition

Copy (in the corner of the code box) and Download ask the bridge for the same text, which it copies or downloads itself.

## Export {#export}

@code src/Main.elm::update.ExportYaml

Export YAML downloads the workspace as canonical, sugared YAML (deck 01).
The bridge writes the file; Elm only asks.

@code src/View.elm::exportButtons

The menu beside it offers the core form too, one shape per kind, as the importer reads it.

# Tests

## Browsing in the browser {#tests}

@code e2e/browse.spec.mjs

`browse.spec.mjs` opens the file, searches, visits each tab, drills and goes back, scrolls to the end of the list, checks that export gives the file back byte for byte, opens a local file and downloads a full example.
