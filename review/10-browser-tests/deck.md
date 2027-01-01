# Driving the real app

## Setup {#setup}

@code playwright.config.mjs

`npm run test:e2e` builds the app, and Playwright serves the build with `vite preview` and drives it in headless Chromium.
The build is served with the deployed site's Content-Security-Policy, so anything that would be blocked there fails here (deck 13).
The files run in parallel, and no two share a page or its in-memory workspaces, so they cannot interfere.

## One page per story {#serial}

@code e2e/changes.spec.mjs

Most files are one story: their steps run in order on one shared page, as a person would use the app: each step starts where the last one left off.
`beforeAll` opens the page and records page errors; the last test asserts there were none.

@code e2e/tabs.spec.mjs

`tabs`, `tab-state`, `replay` and `sign-in` give each test a page of its own instead, since each needs a fresh start; `afterEach` asserts the page had no errors.

## Finding things as a person would {#locators}

@code e2e/edit.spec.mjs::test.new-element-is-created-and-selected..test.no-page-errors

Steps find controls by role and label: the dialog is `getByRole("dialog")`, the picker's input is labelled "Schema", the pills' close buttons are "Remove kind:element".
When a test could not find something this way, that was usually an accessibility gap in the app, fixed there (the dialog role, the per-field enumeration constant labels).
One exception: the list's scroll container has no role, so `browse` finds it by elm-ui's class.

## Waiting for what is expected {#waiting}

Elm renders on the next animation frame, so a value read right after an action can be stale.

@code e2e/search.spec.mjs::test.removing-a-pill-with-its-button

Most steps wait for what they expect (`waitFor`, `expect.poll`).

@code e2e/search.spec.mjs::value..focused

The search box's value is polled until it matches.

@code e2e/edit.spec.mjs::test.picker-offers-only-allowed-kinds..test.the-picker-and-the-new-*

Two steps in `edit` still sleep 300 ms before reading: here, for the picker's suggestions, and before checking a retitled enumeration constant.
They could wait for the text instead.
Scrolling through every option sleeps 120 ms a page, and `tabs` gives the bridge 500 ms to read a late file, since a file that is discarded leaves nothing to wait for.

# The stories

## Each feature's story {#stories}

@code e2e/browse.spec.mjs

`browse`: opening, the overview (each count a search, and Back returns), a top bar without Undo or Redo before any edit, searching, tabs (the OpenAPI tab's comments, colours and links, and the code box, too), drilling, from a member's name or an array member's item names, paging, export in either form, a local file and a full example (deck 05).

@code e2e/tabs.spec.mjs

`tabs`: tabs that load on their own.
A file opens while another is still loading, a failure stays in its tab with Try again, a tab closed while loading stays closed, and the start screen stays when a file finishes (deck 05).

@code e2e/tab-state.spec.mjs

`tab-state`: each tab keeps its place, and an answer goes to the tab that asked (deck 05).
Also what must wait or be refused while something is sent to GitHub: editing, a second save, signing out (deck 12).

@code e2e/edit.spec.mjs

`edit`: drafts, undo and redo, references, rename, delete, new schemas (deck 06).

@code e2e/changes.spec.mjs

`changes`: the Changes view, its log and Copy as Markdown, the edits folded under the log until asked for, and taking back (deck 07).

@code e2e/prims.spec.mjs

`prims`: primitives and enumeration constant constraints (deck 08).

@code e2e/search.spec.mjs

`search`: pills and completions (deck 09).

@code e2e/variants.spec.mjs

`variants`: an array's items made any of several and undone, an object's variants switched between one of and any of, a refused loop, and the New schema dialog's choice (deck 06).

@code e2e/github.spec.mjs

`github`: opening a branch and a file in the old JSON format, saving to a branch, through a fork too, opening a pull request from it, reviewing and merging one, and a reload that keeps the sign-in until Sign out, against a fake GitHub that records what the editor sent (deck 12).

@code e2e/sign-in.spec.mjs

`sign-in`: signing in through a popup, one sign-in shared and renewed by all tabs, and signing out of all of them, also in the middle of a renewal or while a tab is away, against a fake GitHub and a fake sign-in function (deck 12).

@code e2e/replay.spec.mjs

`replay`: a save on a newer main keeps what was merged since, and a change that clashes with it is not saved (deck 12).

@code e2e/unreadable.spec.mjs

`unreadable`: an answer the editor cannot read is an error that says so, never an empty result, and what GitHub has already done is not offered again.

@code e2e/compare.spec.mjs

`compare`: comparing with main, a branch typed in and another open workspace; ticking an edit ticks what it needs, bringing edits in and undoing that, the comparison surviving a reload, and the change log's Copy as Markdown (deck 07).
