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

@code bridge/main.cljs

The page starts here: Vite loads `bridge/main.cljs`, which starts Elm and
wires its ports to `bridge/handle`.

@code src/Ports.elm

The two ports: one out to the bridge, one back in.

## One request, one answer {#ports}

Every request carries an `id` and a `tag`.

@code src/Main.elm::Purpose

Elm remembers what each `id` was for in `pending`, as a `Purpose`.

@code src/Main.elm::send

`send` takes the next id and records its purpose.

@code src/Main.elm::update.FromBridge

When an answer comes back, `update` looks the id up: if the request is no
longer pending (the user moved on, and a newer request replaced it), the
answer is dropped. That is how a slow answer never overwrites a newer view.

## The bridge answers {#handle}

@code bridge/bridge.cljs::handle

`handle` is one `case` over the request's tag.

@code bridge/bridge.cljs::select

Queries go straight to SQLite through `select`, which refuses any statement
SQLite does not report as read-only: the only way to change a workspace is an
edit.

@code bridge/bridge.cljs::edit-result

Edits, undo and redo go through the core's `edit` namespace and come back with
the workspace's problems and undo/redo counts (`edit-result`).

## Workspaces {#workspaces}

@code bridge/bridge.cljs::workspaces

Each open file is a workspace: an in-memory SQLite database named by its
source (`bundled`, or `local-1` for the first file opened from disk). The
bridge keeps the text it was opened from too, for the Changes view (deck 07).

@code src/Main.elm::Workspace

Elm's side of a workspace: its name, counts and changes.

# State lives in the URL

## Routes {#routes}

@code src/Route.elm::Params

Everything you see is in the URL: the workspace, the search (`q`), the
selected schema (`s`), the tab, the example's seed and `view=changes`. So
Back and Forward work, and a link reopens the same view.

@code src/Route.elm::fromUrl

Reading a URL into a route.

@code src/Route.elm::toString

And writing one back.

## sync: the URL drives the loading {#sync}

@code src/Main.elm::setParams

Messages that change what is shown do not load anything themselves: they
change the URL (`setParams`).

@code src/Main.elm::sync

`sync` compares the new route with the old one and loads what differs (the
list when `q` changed, the detail when `s` changed, the tab's data). One path
for clicks, Back and pasted links.

## Refreshing in place {#refresh}

@code src/Main.elm::refresh

After an edit, `refresh` reloads what is on screen without moving: the list
reloads as many rows as it had, and the selected schema's queries run again.

@code src/Main.elm::dropPending

`dropPending` first forgets the requests it replaces.

# Tests

## Where the tests are {#tests}

@code package.json

- `npm test`: the core's tests (example tests and fast-check properties,
  under `core/test/`), then the Elm tests (`tests/`).
- `npm run test:e2e`: Playwright drives the built app (`e2e/`, deck 10).
- `core/test/fixtures/edits.json` is shared: the core applies each edit, and
  the Elm tests check that `Edit.encode` produces it exactly.

@code playwright.config.mjs

The browser tests' setup.
