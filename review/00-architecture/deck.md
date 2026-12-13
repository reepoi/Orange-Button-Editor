# How the pieces fit

## Three layers {#layers}

The editor has three layers, and each deck in `review/` follows one feature
through them:

- **The core** (`core/`, squint): the taxonomy as SQLite tables, with import,
  export, the rules, edits with undo, the diff and example generation. It runs
  in Node for the tests and in the browser for the app.
- **The bridge** (`bridge/`, squint): owns the SQLite databases in the browser
  and answers requests from Elm.
- **The app** (`src/`, Elm with elm-ui): views and state. It never touches
  SQLite directly; it sends SQL and edits through two ports.

The page starts here: Vite loads `bridge/main.cljs`, which starts Elm and
wires its ports to `bridge/handle`.

@code bridge/main.cljs
@code src/Ports.elm

## One request, one answer {#ports}

Every request carries an `id` and a `tag`. Elm remembers what each `id` was
for in `pending`, as a `Purpose`. When an answer comes back, `update` looks the
id up: if the request is no longer pending (the user moved on, and a newer
request replaced it), the answer is dropped. That is how a slow answer never
overwrites a newer view.

<!-- at src/Main.elm Purpose -->
@code src/Main.elm:70-88
<!-- at src/Main.elm send -->
@code src/Main.elm:323-327
<!-- at src/Main.elm update/FromBridge -->
@code src/Main.elm:883-894

## The bridge answers {#handle}

`handle` is one `case` over the request's tag. Queries go straight to SQLite
through `select`, which refuses any statement SQLite does not report as
read-only: the only way to change a workspace is an edit. Edits, undo and redo
go through the core's `edit` namespace and come back with the workspace's
problems and undo/redo counts (`edit-result`).

@code bridge/bridge.cljs::handle
@code bridge/bridge.cljs::select
@code bridge/bridge.cljs::edit-result

## Workspaces {#workspaces}

Each open file is a workspace: an in-memory SQLite database named by its
source (`bundled`, or `local-1` for the first file opened from disk). The
bridge keeps the text it was opened from too, for the Changes view (deck 07).

@code bridge/bridge.cljs::workspaces
<!-- at src/Main.elm Workspace -->
@code src/Main.elm:50-58

# State lives in the URL

## Routes {#routes}

Everything you see is in the URL: the workspace, the search (`q`), the
selected schema (`s`), the tab, the example's seed and `view=changes`. So
Back and Forward work, and a link reopens the same view.

<!-- at src/Route.elm Params -->
@code src/Route.elm:35-41
<!-- at src/Route.elm fromUrl -->
@code src/Route.elm:69-79
<!-- at src/Route.elm toString -->
@code src/Route.elm:82-112

## sync: the URL drives the loading {#sync}

Messages that change what is shown do not load anything themselves: they
change the URL (`setParams`), and `sync` compares the new route with the old
one and loads what differs (the list when `q` changed, the detail when `s`
changed, the tab's data). One path for clicks, Back and pasted links.

<!-- at src/Main.elm setParams -->
@code src/Main.elm:784-801
<!-- at src/Main.elm sync -->
@code src/Main.elm:702-781

## Refreshing in place {#refresh}

After an edit, `refresh` reloads what is on screen without moving: the list
reloads as many rows as it had, and the selected schema's queries run again.
`dropPending` first forgets the requests it replaces.

<!-- at src/Main.elm refresh -->
@code src/Main.elm:513-561
<!-- at src/Main.elm dropPending -->
@code src/Main.elm:340-342

# Tests

## Where the tests are {#tests}

- `npm test`: the core's tests (example tests and fast-check properties,
  under `core/test/`), then the Elm tests (`tests/`).
- `npm run test:e2e`: Playwright drives the built app (`e2e/`, deck 10).
- `core/test/fixtures/edits.json` is shared: the core applies each edit, and
  the Elm tests check that `Edit.encode` produces it exactly.

@code package.json
@code playwright.config.mjs
