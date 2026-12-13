# Opening a file

## Two sources {#open}

The bundled master file opens from the home page; any YAML file opens from
disk through elm/file, into its own workspace (`local-1`, `local-2`...).
Either way `openSource` sends `Open` with where the text comes from, and the
bridge imports it (deck 01). A file read from disk lives only in this page:
after a reload the app says to open it again.

<!-- at src/Main.elm update/OpenBundled -->
@code src/Main.elm:896-901
<!-- at src/Main.elm update/FileRead -->
@code src/Main.elm:909-913
<!-- at src/Main.elm openSource -->
@code src/Main.elm:393-397

## Problems from the start {#problems}

`Opened` carries a full check's problems. The app keeps them by schema name;
list rows and the header show markers, and the `problems` search filter
lists them. After every edit the answer carries the full list again, so the
markers stay current.

<!-- at src/Main.elm respond/POpen#2 -->
@code src/Main.elm:1716-1739
<!-- at src/Main.elm problemsByName -->
@code src/Main.elm:1646-1648

# The list

## Search is SQL {#search-sql}

A search is a list of filters, and each filter is one SQL condition; `compile`
joins them with AND into a WHERE clause with parameters. Item types are
hidden unless the search names a kind or a containment, so drilling into an
element shows its item types. Deck 09 covers the search box itself.

<!-- at src/Search.elm compile -->
@code src/Search.elm:435-450
<!-- at src/Search.elm clause -->
@code src/Search.elm:367-405
<!-- at src/Search.elm showsItemTypes -->
@code src/Search.elm:408-432

## Paging by key {#paging}

The list loads 100 rows at a time by keyset: the next rows after the last
name loaded, which stays fast at any depth and cannot skip or repeat rows. A
scroll near the bottom loads more. After an edit, the list reloads as many
rows as it had, so it does not jump back to the top.

<!-- at src/Taxonomy.elm pageSql -->
@code src/Taxonomy.elm:81-85
<!-- at src/Main.elm loadList -->
@code src/Main.elm:400-411
<!-- at src/Main.elm loadMore -->
@code src/Main.elm:414-430
<!-- at src/Main.elm update/ListScrolled -->
@code src/Main.elm:962-967

## A row {#row}

A row shows the kind and the name, an orange dot when the schema changed
since the file was opened (deck 07), and a red `!` when it breaks a hard
rule. Warnings show only on the schema's own page.

<!-- at src/Main.elm listRow -->
@code src/Main.elm:2353-2392

# A schema

## Four queries {#detail}

Selecting a schema runs four queries at once: the header, its references
(own and inherited, with where each comes from), its primitives over the
lineage and its options over the lineage. Each answer fills its part of
`detail` as it arrives.

<!-- at src/Main.elm loadDetail -->
@code src/Main.elm:433-472
<!-- at src/Taxonomy.elm referencesSql -->
@code src/Taxonomy.elm:152-158
<!-- at src/Taxonomy.elm primitivesSql -->
@code src/Taxonomy.elm:191-193

## The value card {#value-card}

An element's or item type's value at a glance: the primitives merged over the
lineage (one per prop, keeping any format or pattern, each linked to the item
types that declare it) and the options in effect, which are the narrowest set
in the lineage, since the rules guarantee every other set contains it.

<!-- at src/Taxonomy.elm primitives -->
@code src/Taxonomy.elm:220-245
<!-- at src/Taxonomy.elm effectiveOptions -->
@code src/Taxonomy.elm:340-361
<!-- at src/Main.elm valueCard -->
@code src/Main.elm:3316-3436

## Members and references {#details}

The Details tab depends on the kind: an object's members table, with
inherited members marked with their parent; an element's item types; an
array's items. Every name links further into the taxonomy.

<!-- at src/Main.elm details -->
@code src/Main.elm:2736-2825
<!-- at src/Main.elm membersTable -->
@code src/Main.elm:2828-2869

## Drilling, with breadcrumbs {#drill}

Clicking a member drills in: the search becomes `in:Parent`, the member is
selected, and a breadcrumb remembers where you were. Back removes the crumb
again, because `sync` cuts the trail at the step you returned to.

<!-- at src/Main.elm update/Drill -->
@code src/Main.elm:972-984
<!-- at src/Main.elm update/GoCrumb -->
@code src/Main.elm:986-992
<!-- at src/Main.elm crumbs -->
@code src/Main.elm:2328-2338

# The other tabs

## Used by {#used-by}

The schemas that refer to this one, as a tree you open a level at a time;
each level is one query, made when you open it.

<!-- at src/Main.elm update/ToggleUsers -->
@code src/Main.elm:997-1015
<!-- at src/Taxonomy.elm usersSql -->
@code src/Taxonomy.elm:387-389
<!-- at src/Main.elm usersTree -->
@code src/Main.elm:3455-3497

## Example {#example}

The Example tab asks the bridge for an example two levels deep and shows it
as JSON with closed nodes you can open. Opening a level asks again with one
more level; the values do not change, because each node has its own
generator (deck 04). Copy and Download ask for the whole example and the
bridge delivers it itself, so megabytes of JSON never cross the ports.

<!-- at src/Main.elm loadExample -->
@code src/Main.elm:497-510
<!-- at src/Main.elm update/OpenLevel -->
@code src/Main.elm:1017-1032
<!-- at src/Main.elm update/Deliver -->
@code src/Main.elm:1040-1059
<!-- at src/Main.elm jsonLines -->
@code src/Main.elm:3540-3656

## Export {#export}

Export YAML downloads the workspace as canonical YAML (deck 01). The bridge
writes the file; Elm only asks.

<!-- at src/Main.elm update/ExportYaml -->
@code src/Main.elm:1061-1069

# Tests

## Browsing in the browser {#tests}

`browse.spec.mjs` opens the file, searches, visits each tab, drills and goes
back, scrolls to the end of the list, checks that export gives the file back
byte for byte, opens a local file and downloads a full example.

@code e2e/browse.spec.mjs
