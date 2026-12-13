# Review decks

Slide decks that walk through the implementation, one feature each, for
slopscoop.nvim: open a `deck.md` in Neovim,
and moving through it shows each slide's code beside it.

| Deck | Feature |
|---|---|
| `00-architecture` | the core, the bridge and the app; state in the URL |
| `01-core-model` | the SQLite model: tables, lineage, import, export, rules |
| `02-edits` | edits with inverses, commit checks, undo and redo |
| `03-diff` | the diff between two files, dependencies, the change log |
| `04-examples` | random examples that follow the rules |
| `05-app-reading` | the Elm app: opening, the list, a schema, the tabs |
| `06-app-editing` | editing in the app: drafts, the picker, dialogs, undo |
| `07-changes-view` | changes since opening, taking edits back |
| `08-primitives` | editing primitives and per-option constraints |
| `09-search` | the search language, pills and completions |
| `10-browser-tests` | the Playwright tests |

Clojure (squint) code is anchored by name (`path::name`). Elm, SQL and JavaScript have no
SlopScoop query here, so those slides use line anchors, written from a comment that names
the code (`<!-- at src/Main.elm searchBox -->`; see `build.mjs` for the forms). After the
code changes:

```sh
node review/build.mjs            # move the line anchors to where their code is now
node review/build.mjs --check    # only report anchors that are out of date
nvim --headless -u NONE -l review/check.lua path/to/slopscoop.nvim   # resolve every anchor
```
