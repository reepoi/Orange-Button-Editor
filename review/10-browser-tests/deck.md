# Driving the real app

## Setup {#setup}

@code playwright.config.mjs

`npm run test:e2e` builds the app, and Playwright serves the build with
`vite preview` and drives it in headless Chromium. Each file is one story; the
files run in parallel, each with its own page and therefore its own
in-memory workspaces, so they cannot interfere.

## One page per story {#serial}

<!-- at e2e/changes.spec.mjs from "import" until "test(\"no changes at first\"" -->
@code e2e/changes.spec.mjs:3-113

The steps of a file run in order on one shared page, as a person would use
the app: each step starts where the last one left off. `beforeAll` opens the
page and records page errors; the last test asserts there were none.

## Finding things as a person would {#locators}

<!-- at e2e/edit.spec.mjs from "test(\"new element is created" until "test(\"new item type narrows" -->
@code e2e/edit.spec.mjs:144-230

Steps find controls by role and label: the dialog is `getByRole("dialog")`,
the picker's input is labelled "Schema", the pills' close buttons are
"Remove kind:element". When a test could not find something this way, that
was usually an accessibility gap in the app, fixed there (the dialog role,
the per-field enumeration constant labels). One exception: the list's scroll container has
no role, so `browse` finds it by elm-ui's class.

## Waiting for what is expected {#waiting}

Elm renders on the next animation frame, so a value read right after an
action can be stale.

<!-- at e2e/search.spec.mjs from "test(\"removing a pill" to "});" -->
@code e2e/search.spec.mjs:110-113

Most steps wait for what they expect (`waitFor`, `expect.poll`).

<!-- at e2e/search.spec.mjs from "const value = " to "const focused = " -->
@code e2e/search.spec.mjs:13-14

The search box's value is polled until it matches.

<!-- at e2e/edit.spec.mjs from "test(\"picker offers only allowed kinds" until "test(\"remove the member" -->
@code e2e/edit.spec.mjs:54-104

Two steps in `edit` still sleep 300 ms before reading: here, for the picker's
suggestions, and before checking a retitled enumeration constant. They could wait for the
text instead.

# The stories

## Each feature's story {#stories}

@code e2e/browse.spec.mjs

`browse`: opening, the overview (each count a search, and Back returns),
a top bar without Undo or Redo before any edit, searching, tabs (the
OpenAPI tab's comments, colours and links, and the code box, too), drilling,
from a member's name or an array member's item names, paging, export in
either form, a local file and a full example (deck 05).

@code e2e/tabs.spec.mjs

`tabs`: tabs that load on their own. A file opens while another is still
loading, a failure stays in its tab with Try again, a tab closed while loading
stays closed, and the start screen stays when a file finishes (deck 05).

@code e2e/edit.spec.mjs

`edit`: drafts, undo and redo, references, rename, delete, new schemas
(deck 06).

@code e2e/changes.spec.mjs

`changes`: the Changes view, its log and Copy as Markdown, the edits folded
under the log until asked for, and taking back (deck 07).

@code e2e/prims.spec.mjs

`prims`: primitives and enumeration constant constraints (deck 08).

@code e2e/search.spec.mjs

`search`: pills and completions (deck 09).

@code e2e/variants.spec.mjs

`variants`: an array's items made any of several and undone, an object's
variants switched between one of and any of, a refused loop, and the New
schema dialog's choice (deck 06).

@code e2e/github.spec.mjs

`github`: a pasted token, opening a branch and a file in the old JSON
format, saving to a branch and as a pull request through a fork, and
reviewing and merging one, and a reload that keeps the sign-in until Sign
out, against a fake GitHub that records what the editor sent (deck 12).

@code e2e/compare.spec.mjs

`compare`: comparing with main, a branch typed in and another open
workspace; ticking an edit ticks what it needs, bringing edits in and
undoing that, the comparison surviving a reload, and the change log's Copy
as Markdown (deck 07).
