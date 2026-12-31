# Review decks

Slide decks that walk through the implementation, one feature each, for slopscoop.nvim: open a `deck.md` in Neovim, and moving through it shows each slide's code beside it.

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
| `12-github` | GitHub: signing in, opening a branch, saving to one, pull requests |
| `13-deployment` | the dev site: S3, CloudFront and the sign-in function, and how a push deploys them |

Anchors name their code, so they follow it as it moves:

| Anchor | Code |
|---|---|
| `src/Main.elm::update.SearchKey` | a definition, or a branch of a `case` in it |
| `src/View.elm::view.Open#2` | the second branch on that constructor |
| `core/sql/checks.sql::check.name_case` | the query under `-- check: name_case` |
| `core/sql/import.sql::insert.document_meta` | an `INSERT` (or `update.`), by its table |
| `core/test/taxonomy/edit_test.cljs::test.a-rejected-edit-*` | a test, by the start of its title |
| `core/sql/triggers.sql::lineage_self..lineage_remove` | from one symbol to another |

This needs the treesitter parsers for Clojure, Elm, SQL and JavaScript (`:TSInstall clojure elm sql javascript`).
After the code changes, check that every anchor still resolves:

```sh
nvim --headless -u NONE -l review/check.lua path/to/slopscoop.nvim
```
