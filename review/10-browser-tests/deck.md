# Driving the real app

## Setup {#setup}

`npm run test:e2e` builds the app, and Playwright serves the build with
`vite preview` and drives it in headless Chromium. Each file is one story; the
files run in parallel, each with its own page and therefore its own
in-memory workspaces, so they cannot interfere.

@code playwright.config.mjs

## One page per story {#serial}

The steps of a file run in order on one shared page, as a person would use
the app: each step starts where the last one left off. `beforeAll` opens the
page and records page errors; the last test asserts there were none.

<!-- at e2e/changes.spec.mjs from "import" until "test(\"no changes at first\"" -->
@code e2e/changes.spec.mjs:3-25

## Finding things as a person would {#locators}

Steps find controls by role and label, not by CSS classes: the dialog is
`getByRole("dialog")`, the picker's input is labelled "Schema", the pills'
close buttons are "Remove kind:element". When a test could not find
something this way, that was usually an accessibility gap in the app, fixed
there (the dialog role, the per-field option labels).

<!-- at e2e/edit.spec.mjs from "test(\"new element is created" until "test(\"new item type narrows" -->
@code e2e/edit.spec.mjs:92-100

## Waiting, not sleeping {#waiting}

Elm renders on the next animation frame, so a value read right after an
action can be stale. Steps wait for what they expect (`waitFor`,
`expect.poll`) instead of sleeping.

<!-- at e2e/search.spec.mjs from "const value = " to "const focused = " -->
@code e2e/search.spec.mjs:13-14
<!-- at e2e/search.spec.mjs from "test(\"removing a pill" to "});" -->
@code e2e/search.spec.mjs:87-90

# The stories

## Each feature's story {#stories}

- `browse`: opening, searching, tabs, drilling, paging, export, a local file
  and a full example (deck 05)
- `edit`: drafts, references, rename, delete, new schemas (deck 06)
- `changes`: the Changes view and taking back (deck 07)
- `prims`: primitives and option constraints (deck 08)
- `search`: pills and completions (deck 09)

@code e2e/browse.spec.mjs
@code e2e/edit.spec.mjs
@code e2e/changes.spec.mjs
@code e2e/prims.spec.mjs
@code e2e/search.spec.mjs
