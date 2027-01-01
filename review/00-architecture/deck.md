# How the pieces fit

## Three layers {#layers}

The editor has three layers, and each deck in `review/` follows one feature through them:

- **The core** (`core/`, squint): the taxonomy as SQLite tables, with import, export, the rules, edits with undo, the diff and example generation.
  It runs in Node for the tests and in the browser for the app.
- **The bridge** (`bridge/`, squint): owns the SQLite databases in the browser and answers requests from Elm.
- **The app** (`src/`, Elm with elm-ui): views and state.
  It never touches SQLite directly; it sends queries by name, and edits, through ports.

One part runs outside the browser: a small function (`auth/`, squint) that signing in with GitHub needs (decks 12 and 13).

@code bridge/main.cljs

The page starts here: Vite loads `bridge/main.cljs`, which starts Elm and wires its ports to `bridge/handle`.
In the GitHub sign-in's popup it starts no app, and only hands over the code (deck 12).

@code src/Ports.elm

Requests go out to the bridge on one port, and answers come back on another.
A third, `userChanged`, is no answer: it says who is signed in when another tab signed in or out.

## One request, one answer {#ports}

Elm and the bridge talk in messages: Elm sends a request, and the bridge sends back an answer, some time later.
Every request carries an `id` and a `tag`.

- The `tag` says what kind of message it is: `Query` or `Save`, say, and their answers `Rows` and `Saved`.
- The `id` is a number no other request has.
  The answer carries the same one, so Elm knows which request it answers, though answers can come back in another order.

@code src/Request.elm::Request

The type lists every request the app can make, and `encode` in the same module is the only code that writes their tags and field names.
The compiler checks each call.

@code src/Model.elm::Purpose

Elm remembers what each `id` was for in `pending`, as a `Purpose`.
A request about a tab names the tab (`InTab`), and its answer goes to that tab, whatever is on screen when it comes.

@code src/Requests.elm::send

`send` takes the next id and records its purpose.

@code src/Main.elm::update.FromBridge

When an answer comes back, `update` looks the id up: if the request is no longer pending (the user moved on, and a newer request replaced it), the answer is dropped.
That is how a slow answer never overwrites a newer view.

## The bridge answers {#handle}

@code bridge/bridge.cljs::handlers

`handlers` maps each request's tag to what answers it, and `handle` adds the id and turns an error into an answer.
The work is in modules beside it: `workspace` (the open files, and the only code that sets what one holds), `source`, `changes`, `saving`, `deliver`, `github`, and `session`, which knows who is signed in.

@code core/src/taxonomy/queries.cljs::run

Queries go to the core by name (`Members`, `ListPage`…), with the fields each reads: no SQL crosses the ports.
All of them only read, so the only way to change a workspace is an edit.

@code bridge/bridge.cljs::edit-result

Edits, undo and redo go through the core's `edit` namespace and come back with the workspace's problems and undo/redo counts (`edit-result`).

## Requests overlap {#overlap}

The bridge waits for GitHub, and for a file to be imported, with `js-await`.
The code reads as one sequence, but other requests can run during each wait: a save takes seconds.
So what was true before a wait may not be after it.

@code bridge/changes.cljs::revert!

Where it can, the bridge does all its waiting first, then reads and changes the workspace with no wait between.
An edit then comes before all of it or after.

@code bridge/workspace.cljs::saving!

A save has to wait for GitHub in the middle.
So the workspace cannot be edited until it is done.

@code bridge/workspace.cljs::edit!

Every edit goes through `edit!`, which refuses it while the workspace is being saved.
The page offers none then either (`isSaving` in `src/Requests.elm`).

@code tests/workspace.test.mjs::test.a-workspace-cannot-be-edited-while-*..test.an-edit-made-while-a-take-back-*

The tests try each kind of edit during a save, and make one during a take-back.

## Workspaces {#workspaces}

@code bridge/workspace.cljs::workspaces

Each open file is a workspace: an in-memory SQLite database named by its source (`bundled`, `local-1` for the first file opened from disk, or a GitHub branch or pull request).
The bridge keeps the text it was opened from too, for the Changes view (deck 07).

@code src/Model.elm::Workspace

Elm's side of a workspace: what it knows of the file as a whole, and one part for each panel.

@code src/Model.elm::Tab

A tab has a source, a title and the URL's params, and its file is loading, could not open, or is an open `Workspace` (`TabFile`).
Everything a tab shows is in the tab, so tabs cannot mix (deck 05).

## The app's modules {#modules}

@code src/Main.elm

`Main` starts the app (`init`) and says what each message does (`update`), or hands it to the module it belongs to.
The rest is in modules, none of which import each other in a circle:

- `Model`: the types, the messages, and the functions that read and change one tab's part.
- `Answers`: what each answer from the bridge does; `Answer` reads them, and one it cannot read is an error to show.
- `Query`: what the panels ask of the core, by name.
- `Requests`: asking for what a page shows, and opening, moving and closing tabs.
- `Update.Dialog`, `Update.Editor` and `Update.SourceForm`: what the messages of each do. `Msg` carries each group as one: `InDialog`, `InEditor` and `InSourceForm`.
- `Dialogs`, `Fields`, `Suggest`, `GitHub` and `Changed` (the lists in the Changes view): the logic of each of those.
- `View`: the page, with one module under `src/View/` for each part of it.

@code src/Answers.elm::signedInAs

Signing in goes on to what asked for it.
That is always a dialog, so `Answers` calls `Update.Dialog` and never needs `Main`.

# State lives in the URL

## Routes {#routes}

@code src/Route.elm::Params

Everything you see is in the URL: the workspace, the search (`q`), the selected schema (`s`), the tab, the example's seed and `view=changes`.
So Back and Forward work, and a link reopens the same view.

@code src/Route.elm::fromUrl

Reading a URL into a route.

@code src/Route.elm::toString

And writing one back.

## The URL drives the loading {#sync}

@code src/Requests.elm::setParams

Messages that change what is shown do not load anything themselves: they change the URL (`setParams`).

@code src/Requests.elm::show

`show` puts what the URL names on screen: a tab that is open takes the URL's params, and a source without a tab gets one.

@code src/Requests.elm::load

`load` compares a tab's new params with its old ones and loads what differs (the list when `q` changed, the detail when `s` changed, the tab's data).
One path for clicks, Back and pasted links.
A tab that comes back on screen has its params still, so it is where it was left.

## Refreshing in place {#refresh}

@code src/Requests.elm::refresh

After an edit, `refresh` reloads what is on screen without moving: the list reloads as many rows as it had, and the selected schema's queries run again.

@code src/Requests.elm::forget

`forget` first drops the requests it replaces.

# Tests

## How it's tested {#method}

Each layer is tested where its guarantees live:

- **The core** carries the correctness: import, export, the rules, edits, undo, the diff and examples.
  Its tests are mostly fast-check properties over the real taxonomy and over taxonomies that random edits make: a round trip gives the same bytes, undoing everything gives the start back, applying a diff gives the target exactly.
  Example tests pin down what a property cannot name, such as each rule broken on purpose (deck 01) or the change log's sentences (deck 03).
- **Between the core and Elm**, a fixture of one edit of each kind is the contract: the core applies it, Elm must encode it exactly (deck 02).
- **Between Elm and the bridge**, a fixture of each request is the contract in the same way (below).
- **The Elm tests** cover the app's pure logic: URLs read back as the route they wrote, the search language and box as properties (deck 09), what the app says of an answer it cannot read (`AnswerTest`), links pasted from GitHub (`GitHubTest`), what a new list of edits keeps of the choices made in the old one (`ChangedTest`), and that its list of primitives is the core's (`TaxonomyTest`).
- **The browser tests** drive the built app as a person would, one story per feature, and fail on any page error (deck 10).
  GitHub is always a fake answering inside the page, so no test writes to a real repository (deck 12).
- **The sign-in function and the site's routing** are tested in Node (decks 12 and 13).
- `scripts/check_scales.mjs` runs first and fails on a spacing, radius or colour off the design's scales (deck 05).

@code core/test/taxonomy/helpers.cljs::fc-options

Properties use a fixed seed, so a failure repeats; `FC_SEED=random` tries new cases and `FC_RUNS` runs more of them.

## Where the tests are {#tests}

@code package.json

- `npm test`: the core's tests (example tests and fast-check properties, under `core/test/`), those of the bridge, the sign-in function and the site's routing, then the Elm tests (all in `tests/`).
- `npm run test:e2e`: Playwright drives the built app (`e2e/`, deck 10).
- `core/test/fixtures/edits.json` is shared: the core applies each edit, and the Elm tests check that `Edit.encode` produces it exactly.

@code playwright.config.mjs

The browser tests' setup.

## Both sides of a request {#request-tests}

@code tests/fixtures/requests.json

One of each request the app makes, in an order the bridge can answer them in.

@code tests/RequestTest.elm::suite

Elm must write each one exactly.

@code tests/bridge.test.mjs

The real bridge runs them in Node, with a fake GitHub.
Each must get the answer the fixture names, and the bridge must read every field sent and none that was not.
So a name spelled differently on the two sides fails a test.

@code tests/workspace.test.mjs

The same real bridge, for what a workspace remembers from one request to the next: what is saved, what its changes are measured from, and edits tried while a request waits.

@code tests/signin.test.mjs

What happens to the sign-in is decided in a module that does nothing itself (deck 12), so its tests need no browser.

## URLs read back {#route-tests}

@code tests/RouteTest.elm::suite

Since the URL is the state, `RouteTest` checks that each kind of workspace URL reads as its route and is written back the same: a branch whose ref has slashes, a pull request by its number, and what a workspace is compared with, for every kind of source.
A URL that names nothing reads as `NotFound`, and a comparison with nothing readable is dropped, not an error.
Different refs, and a pull request and a branch named like it, must be different databases.
