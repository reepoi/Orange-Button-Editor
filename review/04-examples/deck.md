# Random examples that follow the rules

## What it makes {#idea}

<!-- at core/src/taxonomy/example.cljs from "(ns taxonomy.example" until ";; Seeded randomness" -->
@code core/src/taxonomy/example.cljs:1-11

The Example tab shows a random instance of a schema: every member of an
object, every primitive of an element, values that follow types, formats,
patterns and enumerations.

@code core/src/taxonomy/example.cljs::generate

A seed makes it repeatable, so a URL with `seed=7` always shows the same
example.

## One generator per node {#generators}

Every node draws from its own generator, seeded from the seed and the node's
path. So a node's value does not depend on its siblings or on how deep the
example is opened: opening one more level in the UI shows exactly what Copy
and Download give.

@code core/src/taxonomy/example.cljs::hash32

FNV-1a hashes the path.

@code core/src/taxonomy/example.cljs::generator

mulberry32 makes the numbers.

@code core/src/taxonomy/example.cljs::rng-at

A node's generator, from the seed and its path.

## Read once, draw many {#model}

@code core/src/taxonomy/model.cljs::model

`model` reads the taxonomy into maps once. It lives in its own namespace,
since the resolved definition (deck 11) walks the same maps.

@code bridge/bridge.cljs::taxonomy-model

The bridge keeps it per workspace.

@code bridge/bridge.cljs::changed!

It drops it after any edit (`changed!`), so Regenerate does not query SQLite.

# Values

## Primitives over the lineage {#primitives}

@code core/src/taxonomy/model.cljs::primitives

An element's value is the union of its item types' primitives. Each prop has
one declaration (the rules make the lineage agree), and each enumerated field
takes the enumeration constants in effect: the narrowest set in the lineage. It also notes
which item types declare each prop and which one owns the enumeration constants, for the
resolved definition's comments.

## Units before values {#units-first}

@code core/src/taxonomy/example.cljs::primitive-instance

Enumerated fields are drawn first, Unit before Value, because a unit can
constrain the value: Unit `LEI` requires Value to match `^[0-9A-Za-z]{20}$`.
A period's EndTime comes after its StartTime.

@code core/src/taxonomy/model.cljs::enum-const-constraints

A unit is drawn only if some Value enumeration constant meets its constraint, so the
example never paints itself into a corner.

## Scalars from formats and patterns {#scalars}

@code core/src/taxonomy/example.cljs::scalar

Dates and date-times are written in their format; other strings are a word
and a number (`kestrel-42`). A number is a whole number shifted 0 to 3
decimal places, and is passed back with that accuracy.

@code core/src/taxonomy/example.cljs::accuracy!

Decimals and Precision say how accurate Value is, so they come from how it
was drawn, not from the number as JSON writes it: 9000 shifted 3 places is
Value `9`, Decimals 3, Precision 4, though JSON drops the zeros of 9.000.

@code core/src/taxonomy/example.cljs::from-pattern

A value with a pattern is drawn from the pattern with randexp, using the
node's generator so it stays repeatable.

## Objects and arrays {#instance}

@code core/src/taxonomy/example.cljs::instance

An object or array inside itself is left out (no member is required, so this
stays valid) and the example stays finite. Below the depth limit a node comes
back closed, listed in `collapsed`, for the UI to open, unless its path is
among the ones opened by a click: those get one more level.

@code core/src/taxonomy/model.cljs::members

An object has all its members, own and inherited; each comes with the schema
that lists it.

# Tests

## Valid, stable, and robust {#tests}

<!-- at core/test/taxonomy/example_test.cljs from "(test \"a full example of every schema" until "(test \"identifiers follow" -->
@code core/test/taxonomy/example_test.cljs:29-38

A full example of every schema validates against the exported file with a
JSON Schema validator.

<!-- at core/test/taxonomy/example_test.cljs from "(test \"property: opening fewer levels" until "(test \"property: examples are valid" -->
@code core/test/taxonomy/example_test.cljs:99-125

Properties check that opening fewer levels, or a single node, shows the same
values, that opening one node leaves the others closed, and that a seed always
gives the same example. Another (not shown) checks that examples
stay valid on taxonomies changed by random edits.
