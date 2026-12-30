# Review decks

Slide decks that walk through the implementation, one feature each, for
slopscoop.nvim: open a `deck.md` in Neovim,
and moving through it shows each slide's code beside it.

| Deck | Feature |
|---|---|
| `00-architecture` | the core, the bridge and the app; state in the URL; how it is tested |
| `01-core-model` | the SQLite model: tables, lineage, import, export, rules |
| `02-edits` | edits with inverses, commit checks, undo and redo |
| `03-diff` | the diff between two files, dependencies, the change log |
| `04-examples` | random examples that follow the rules |
| `05-app-reading` | the Elm app: opening files in tabs, the list, a schema, its views |
| `06-app-editing` | editing in the app: drafts, the picker, dialogs, undo |
| `07-changes-view` | changes since opening, taking edits back |
| `08-primitives` | editing primitives and per-constant constraints |
| `09-search` | the search language, pills and completions |
| `10-browser-tests` | the Playwright tests |
| `11-resolved-definition` | the OpenAPI tab: a schema as the file writes it, its elements resolved, with comments on where parts come from |
| `12-github` | GitHub: a pasted token, opening a branch, saving as a pull request |

Most anchors name their code (`src/Main.elm::update.SearchKey`,
`bridge/bridge.cljs::revert!`), so they follow it as it moves. This needs the treesitter
parsers for Clojure, Elm, SQL and JavaScript (`:TSInstall clojure elm sql javascript`).

Excerpts that are not one named thing, such as a run of SQL statements, part of a test file,
or one of two `case` branches on the same constructor, are line ranges. Each sits under a
comment that names the code (`<!-- at core/sql/checks.sql from "-- check: x" until "-- check: y" -->`;
see `build.mjs` for the forms). After the code changes:

```sh
node review/build.mjs            # move the line ranges to where their code is now
node review/build.mjs --check    # only report line ranges that are out of date
nvim --headless -u NONE -l review/check.lua path/to/slopscoop.nvim   # resolve every anchor
```
