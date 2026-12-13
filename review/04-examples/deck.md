# Random examples that follow the rules

## What it makes {#idea}

The Example tab shows a random instance of a schema: every member of an
object, every primitive of an element, values that follow types, formats,
patterns and enumerations. A seed makes it repeatable, so a URL with
`seed=7` always shows the same example.

@code core/src/taxonomy/example.cljs:1-10
@code core/src/taxonomy/example.cljs::generate

## One generator per node {#generators}

Every node draws from its own generator, seeded from the seed and the node's
path. So a node's value does not depend on its siblings or on how deep the
example is opened: opening one more level in the UI shows exactly what Copy
and Download give. FNV-1a hashes the path; mulberry32 makes the numbers.

@code core/src/taxonomy/example.cljs::hash32
@code core/src/taxonomy/example.cljs::generator
@code core/src/taxonomy/example.cljs::rng-at

## Read once, draw many {#model}

`model` reads the taxonomy into maps once; the bridge keeps it per workspace
and drops it after any edit (`changed!`), so Shuffle does not query SQLite.

@code core/src/taxonomy/example.cljs::model
@code bridge/bridge.cljs::example-model
@code bridge/bridge.cljs::changed!

# Values

## Primitives over the lineage {#primitives}

An element's value is the union of its item types' primitives. Each prop has
one declaration (the rules make the lineage agree), and each enumerated field
takes the options in effect: the narrowest set in the lineage.

@code core/src/taxonomy/example.cljs::primitives

## Units before values {#units-first}

Enumerated fields are drawn first, Unit before Value, because a unit can
constrain the value: Unit `LEI` requires Value to match `^[0-9A-Za-z]{20}$`.
A unit is drawn only if some Value option meets its constraint, so the
example never paints itself into a corner. A period's EndTime comes after
its StartTime.

@code core/src/taxonomy/example.cljs::primitive-instance
@code core/src/taxonomy/example.cljs::option-constraints

## Scalars from formats and patterns {#scalars}

A value with a pattern is drawn from the pattern with randexp, using the
node's generator so it stays repeatable; dates and date-times are written in
their format; other strings are a word and a number (`kestrel-42`). Decimals
and Precision stay small (0 to 6).

@code core/src/taxonomy/example.cljs::scalar
@code core/src/taxonomy/example.cljs::from-pattern

## Objects and arrays {#instance}

An object has all its members, own and inherited. An object or array inside
itself is left out (no member is required, so this stays valid) and the
example stays finite. Below the depth limit a node comes back closed, listed
in `collapsed`, for the UI to open.

@code core/src/taxonomy/example.cljs::instance
@code core/src/taxonomy/example.cljs::members

# Tests

## Valid, stable, and robust {#tests}

A full example of every schema validates against the exported file with a
JSON Schema validator. Properties check that opening fewer levels shows the
same values and that a seed always gives the same example, and that examples
stay valid on taxonomies changed by random edits.

<!-- at core/test/taxonomy/example_test.cljs from "(test \"a full example of every schema" until "(test \"identifiers follow" -->
@code core/test/taxonomy/example_test.cljs:28-37
<!-- at core/test/taxonomy/example_test.cljs from "(test \"property: opening fewer levels" until "(test \"property: examples are valid" -->
@code core/test/taxonomy/example_test.cljs:75-90
