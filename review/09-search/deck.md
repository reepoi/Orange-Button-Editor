# The search language

## Words and filters {#language}

@code src/Search.elm::Filter

A search is words. A word like `kind:element`, `in:Device` or `changed` is a
filter; any other word is free text, matched against names and descriptions.

@code src/Search.elm::parse

`parse` reads a search into filters, skipping empty words.

@code src/Search.elm::token

One word: a known key before a colon, a flag, or free text.

@code src/Search.elm::toText

`toText` writes a filter back, so the URL can hold the text form.

## Filters are SQL {#sql}

@code core/src/taxonomy/queries.cljs::clause

The core makes each filter one condition over `schema s`.
`contains:X` lists the schemas that refer to X.
`in*:` and `contains*:` follow references all the way down or up with a recursive query.

@code core/src/taxonomy/queries.cljs::contained

`in:X` lists what X refers to, its inherited members included: the
references of every schema in X's lineage.

`undescribed` lists the schemas with no description, the rule the
overview's "No description" counts link to.

# Pills

## The search box's state {#box}

@code src/Search.elm::Box

The box holds the finished filters as pills and the text being typed.
Filters combine with AND, so the box can always put pills first and text
after.

@code src/Search.elm::toQuery

The URL keeps the text form.

@code src/Search.elm::fromQuery

A URL from elsewhere (a link, drilling, Back) refills the box.

@code src/Requests.elm::load

`load` refills it only when the URL's search differs from the box's, so the
URL updates the box itself makes leave the typing alone.

## Typing makes pills {#typing}

@code src/Search.elm::typed

When the input changes, every filter followed by a space becomes a pill;
free text and the word still being typed stay text.

@code src/Search.elm::backspace

Backspace in an empty box takes the last pill back as text, to edit it.

@code src/Suggest.elm::searchUpdated

After either, the app updates the URL and asks for completions.

## Keeping the focus {#focus}

@code src/View/List.elm::searchBox

The pills and the input share one wrapping row, so the input follows the
last pill and takes the rest of its line, or starts the next one. A click
anywhere in the box focuses the input.

Two details keep the cursor in the box when a pill appears. The input comes
first in the DOM and CSS `order` shows it after the pills, so adding or
removing a pill never moves it; and it always has a placeholder (empty beside
pills). Otherwise elm-ui builds a different DOM, the input is replaced, and
the focus is lost mid-typing.

# Completions

## What is offered {#completion}

@code src/Search.elm::completion

The word being typed decides: a few letters offer the filter keys and flags;
`kind:` offers the kinds; `in:`, `contains:` and their deep forms offer schema
names, which need a query.

@code src/Search.elm::keys

The keys and flags, with what each does.

@code src/Suggest.elm::blankOffer

An empty box offers them all while it has the focus (`update.SearchFocused`),
and again whenever a pill empties it.

@code src/Search.elm::withoutPresent

Never a kind of pill the box already has: with a `kind:` pill, neither `kind:`
nor any `kind:…` is offered; with `root`, not `root`. Typing one by hand still
works.

@code core/src/taxonomy/queries.cljs::queries

The names query, `Names`, eight at most.

## Choosing one {#accept}

@code src/Main.elm::update.SearchKey

Arrow keys move, Enter or Tab take one, Escape closes the list.

@code src/Main.elm::update.AcceptCompletion

A click works too (on mousedown, with the default prevented, so the input
keeps the focus).

@code src/Search.elm::accept

Taking a key like `in:` waits for its value; anything else finishes the pill.

## Never a stale name {#stale}

@code src/Suggest.elm::visibleCompletions

Names arrive from a query, and an answer for an earlier word can still be on
screen while the newer one runs. The list shows only completions that still
fit the word, so Enter can never take a name for something you are no longer
typing. An empty box shows the filters `blankOffer` chose.

# Tests

## Properties {#properties}

@code tests/SearchTest.elm

`SearchTest` generates random filters and boxes: a filter reads back from
its text, a box reads back from its query, typing a filter and a space makes
it a pill, and Backspace undoes that. These found that an empty search read
as one empty word.

## In the browser {#browser}

@code e2e/search.spec.mjs

`search.spec.mjs` types pills, completes with the keyboard and the mouse,
checks the focus stays, edits a pill with Backspace, and checks that a URL
becomes pills and that drilling adds one. It checks that a focused empty box
offers the filters but no kind of pill it has, and that an object in the list
opens to its members in order.
