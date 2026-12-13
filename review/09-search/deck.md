# The search language

## Words and filters {#language}

A search is words. A word like `kind:element`, `in:Device` or `changed` is a
filter; any other word is free text, matched against names and descriptions.
`parse` reads a search into filters, and `toText` writes one back, so the URL
can hold the text form.

<!-- at src/Search.elm Filter -->
@code src/Search.elm:31-41
<!-- at src/Search.elm parse -->
@code src/Search.elm:50-52
<!-- at src/Search.elm token -->
@code src/Search.elm:55-104
<!-- at src/Search.elm toText -->
@code src/Search.elm:107-139

## Filters are SQL {#sql}

Each filter is one condition over `schema s`. `in:X` lists what X refers to,
its inherited members included (through lineage); `contains:X` lists the
schemas that refer to X. `in*:` and `contains*:` follow references all the
way down or up with a recursive query.

<!-- at src/Search.elm clause -->
@code src/Search.elm:367-405
<!-- at src/Search.elm contained -->
@code src/Search.elm:346-350

# Pills

## The search box's state {#box}

The box holds the finished filters as pills and the text being typed. The
URL keeps the text form (`toQuery`); a URL from elsewhere (a link, drilling,
Back) refills the box with `fromQuery`. Filters combine with AND, so the box
can always put pills first and text after.

<!-- at src/Search.elm Box -->
@code src/Search.elm:156-161
<!-- at src/Search.elm fromQuery -->
@code src/Search.elm:164-173
<!-- at src/Search.elm toQuery -->
@code src/Search.elm:176-180
<!-- at src/Main.elm sync -->
@code src/Main.elm:702-781

## Typing makes pills {#typing}

When the input changes, every filter followed by a space becomes a pill;
free text and the word still being typed stay text. Backspace in an empty
box takes the last pill back as text, to edit it.

<!-- at src/Search.elm typed -->
@code src/Search.elm:183-211
<!-- at src/Search.elm backspace -->
@code src/Search.elm:214-222
<!-- at src/Main.elm searchUpdated -->
@code src/Main.elm:637-657

## Keeping the focus {#focus}

Two details of the view keep the cursor in the box when a pill appears:
the pills have their own container, always present, and the input always has
a placeholder (empty beside pills). Otherwise elm-ui builds a different DOM,
the input is replaced, and the focus is lost mid-typing.

<!-- at src/Main.elm searchBox -->
@code src/Main.elm:2128-2239

# Completions

## What is offered {#completion}

The word being typed decides: a few letters offer the filter keys and flags,
with what each does; `kind:` offers the kinds; `in:`, `contains:` and their
deep forms offer schema names, which need a query.

<!-- at src/Search.elm completion -->
@code src/Search.elm:262-295
<!-- at src/Search.elm keys -->
@code src/Search.elm:248-259
<!-- at src/Taxonomy.elm namesSql -->
@code src/Taxonomy.elm:100-103

## Choosing one {#accept}

Arrow keys move, Enter or Tab take one, Escape closes the list, and a click
works too (on mousedown, with the default prevented, so the input keeps the
focus). Taking a key like `in:` waits for its value; anything else finishes
the pill.

<!-- at src/Search.elm accept -->
@code src/Search.elm:298-313
<!-- at src/Main.elm update/SearchKey -->
@code src/Main.elm:918-948
<!-- at src/Main.elm update/AcceptCompletion -->
@code src/Main.elm:950-951

## Never a stale name {#stale}

Names arrive from a query, and an answer for an earlier word can still be on
screen while the newer one runs. The list shows only completions that still
fit the word, so Enter can never take a name for something you are no longer
typing.

<!-- at src/Main.elm visibleCompletions -->
@code src/Main.elm:660-672

# Tests

## Properties {#properties}

`SearchTest` generates random filters and boxes: a filter reads back from
its text, a box reads back from its query, typing a filter and a space makes
it a pill, and Backspace undoes that. These found that an empty search read
as one empty word.

@code tests/SearchTest.elm

## In the browser {#browser}

`search.spec.mjs` types pills, completes with the keyboard and the mouse,
checks the focus stays, edits a pill with Backspace, and checks that a URL
becomes pills and that drilling adds one.

@code e2e/search.spec.mjs
