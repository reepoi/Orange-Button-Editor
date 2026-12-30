# The tables

## One row per schema {#schema}

@code core/sql/schema.sql::schema

Every entry in `components.schemas` is one row of `schema`, with one of four
kinds: element, object, array or item type. The kind is fixed for life (a
trigger refuses changing it); the diff turns a kind change into a delete and
a create. Description and usage tips are never NULL: export always writes
them. `deprecated` is 0 or 1; export writes `deprecated: true` right after the
description, at the top of the schema in every kind, and leaves the key out
when it is 0, so no schema says `deprecated: false`.

## Every $ref is a reference row {#references}

<!-- at core/sql/schema.sql from "-- Which schemas a schema contains" until "-- Item types the ordering" -->
@code core/sql/schema.sql:17-48

One table holds every reference, whatever its shape in YAML (`allOf`, object
members, `items`, `items.oneOf`, an object's variants...), as `(parent,
relation, child)`. "Used by", rename and cycle checks are then single
queries. `allowed_reference` lists the triples a reference may have; a
trigger and a check enforce it.

An object's variants are a `oneOf` or `anyOf` list of objects beside its
`allOf`: a value of it is also exactly one, or at least one, of them. Unlike
its parents, they add no lineage.

## Item types: primitives, enumeration constants, constraints {#item-types}

<!-- at core/sql/schema.sql from "-- Item types: the primitives" until "-- Document-level fields" -->
@code core/sql/schema.sql:62-105

An item type declares primitives (`Value`, `Unit`, `Decimals`, ...), each with
a JSON type, an optional format or pattern, array and required flags
(`item_type_property`). It may enumerate one field (`enum_const`, its
`oneOf`), and a constant may constrain another primitive (`enum_const_prop`:
Unit `LEI` requires Value to match a pattern). Consts are stored as JSON text,
so `3` and `"3"` stay different.

## Lineage, kept by triggers {#lineage}

@code core/sql/schema.sql::lineage

`lineage` holds every (schema, ancestor) pair through `allOf`, including the
schema itself. Almost every rule asks "what does this schema inherit", so it
is a table instead of a recursive view, which was about 100 times slower.

@code core/sql/schema.sql::lineage_ancestor

An index for the other direction: everything below an ancestor.

<!-- at core/sql/triggers.sql from "CREATE TRIGGER lineage_self" until "\u0000" -->
@code core/sql/triggers.sql:42-81

Triggers keep it current. Removing an edge forgets the ancestors of
everything below the parent and rebuilds them from the edges that remain.

<!-- at core/test/taxonomy/lineage_test.cljs from "(test \"property: after any sequence" until "\u0000" -->
@code core/test/taxonomy/lineage_test.cljs:24-48

A property test applies random reference changes and deletes and compares
lineage with its recomputation from scratch.

# Import

## From YAML to rows {#import}

@code core/src/taxonomy/import.cljs::import-yaml

`import-yaml` parses the file with the YAML core schema (dates stay strings),
desugars it to the core form (see Syntax sugar), then loads it in one
transaction. If anything cannot be represented (a schema
of no kind, a dangling `$ref`) it throws and nothing is kept. The result
carries a full check's problems, which the app shows as markers.

@code core/src/taxonomy/import.cljs::load-rows!

The load itself, in one transaction.

## The transform is SQL {#import-sql}

The whole document is staged as one JSON value, and `import.sql` turns it
into rows with SQLite's JSON functions.

<!-- at core/sql/import.sql from "-- Classify" until "-- The part of each schema" -->
@code core/sql/import.sql:18-36

Classifying a schema's kind is the interesting part: in the core form, an
item type's own `allOf` part has no `type`, which tells it apart from an
object's or array's inline part.

<!-- at core/sql/import.sql from "-- References, by name first" until "-- lineage in one pass" -->
@code core/sql/import.sql:58-93

References are loaded by name, then resolved to ids. Triggers are created
after the bulk load, so the load does not pay for them row by row. An
object's variants are read from the top of its body, beside the `allOf`.

## Only modelled keys {#modelled}

<!-- at core/sql/import.sql from "-- Document-level fields" until "-- Stage: one row per schema" -->
@code core/sql/import.sql:6-11

Import reads the keys the editor models and drops every other key, so a
workspace holds nothing the editor cannot show. At the top of the file those
are `openapi`, `info`, `paths` and `servers`, the last two kept as read.

@code core/src/taxonomy/export.cljs::document

Export writes from the rows alone, so a dropped key cannot come back. Of
`info` it writes the version, title and description.

# Export

## Canonical output {#export}

Export writes the file in one canonical form. Because the master file is
already canonical, export(import(file)) gives the same bytes, so a one-word
edit is a one-line diff.

@code core/src/taxonomy/export.cljs::document

Schemas by name, keys in the design guide's order.

@code core/src/taxonomy/export.cljs::reference-query

References in the reference order rules: an element's basic item type first,
its time interval last.

@code core/src/taxonomy/export.cljs::yaml-options

Enumeration constants by const.

@code core/src/taxonomy/export.cljs::export-yaml

`document` builds the core form; `export-yaml` writes it sugared unless asked
for the core form, which the app's Export menu offers.

# Syntax sugar

## Two forms of one file {#sugar}

@code core/src/taxonomy/sugar.cljs::sugar-schema

OpenAPI can write the same schema in several ways. Import and export work
with one form per kind, the core form: metadata on top, an array's items
always a list, every part of an object, array or composing item type in an
`allOf`. The file is written in a compact, sugared form. `sugar-schema`
merges a one-part `allOf` into the schema (an object without parents, an
array, an element with one item type, which becomes a `$ref`), lifts an
inline part beside its parents, writes a list of one item schema as a
`$ref`, and puts an enumeration of one required primitive under it.

@code core/src/taxonomy/sugar.cljs::lift

Lifting puts the part's keys where the `allOf` was, and leaves the schema
alone when a key would clash. A composing item type gets `type: object`, so
it is not read back as an element.

@code core/src/taxonomy/sugar.cljs::desugar-schema

`desugar-schema` reads either form: a schema with an inline part is already
in the core form. Otherwise the shape tells the kind: a top-level `$ref` is an element,
`type: array` an array, `type: object` with members that are all `$ref`s an
object, any other `type: object` an item type.

@code core/src/taxonomy/sugar.cljs::required-lookup

An enumeration moves under its primitive only when the primitive is required
here or in what the schema composes; otherwise a missing field would pass
the nested form and fail the top-level one.

@code core/src/taxonomy/sugar.cljs::sugar-enum

Every enumeration constant must name only that primitive: one whose Unit constants set a
pattern on Value keeps the top-level form.

# Rules

## Rules that span rows are SQL checks {#checks}

<!-- at core/sql/checks.sql from "-- Rules that span rows" until "-- check: array_items" -->
@code core/sql/checks.sql:1-18

Each rule in `checks.sql` is one query after a `-- check: <name> <hard|soft>`
line, returning the schema it names and what is wrong. Hard problems refuse
an edit; soft ones are warnings.

@code core/src/taxonomy/checks.cljs::checks

`checks` parses the file.

@code core/src/taxonomy/checks.cljs::run

`run` fills `temp.check_scope` with the schemas an edit touched, and rules
about lineage also cover everything below them through the `affected` view.

## Rules for variants {#variant-checks}

<!-- at core/sql/checks.sql from "-- check: object_variants" until "-- check: element_basic_item_type" -->
@code core/sql/checks.sql:27-60

An object has `oneOf` or `anyOf` variants, not both. An object checks a value
against its variants and each variant against what it inherits; if that
leads back to the object (Device one of DeviceModule, which inherits from
Device), checking a value never ends, so the rules refuse it. The edit that
closes such a loop may touch only a schema the lineage passes through, so
the loop is followed from every object, and reported when a schema on its
way is in scope.

<!-- at core/sql/checks.sql from "-- check: oneof_objects" until "-- check: unused" -->
@code core/sql/checks.sql:299-310

No object requires a member, so `oneOf` over two objects fails for every
value: one that matches one matches the other. That is a warning, since the
file is still valid OpenAPI.

## An item type's primitives {#primitive-checks}

<!-- at core/sql/checks.sql from "-- check: no_primitives" until "-- check: one_enumerated_field" -->
@code core/sql/checks.sql:155-196

An item type declares a primitive or composes an item type: one that does
neither describes no value. And it enumerates only a primitive it declares
itself. PowerItemType can list units for Unit because it declares Unit; an
item type that composes it declares Unit too before narrowing that list, so
the enumeration always sits beside its primitive in the file.

## A rule, for example {#enum-compatible}

<!-- at core/sql/checks.sql from "-- check: enum_compatible" until "-- check: enum_const_field" -->
@code core/sql/checks.sql:111-162

Enumerations along a lineage must be compatible: a descendant offers only
enumeration constants its ancestor has, and two unrelated item types in one lineage (two
item types an element composes) must have nested enumerations, so the
narrower set is the one in effect.

## Rules about one row are triggers {#triggers}

<!-- at core/sql/triggers.sql from "-- A reference must match" until "CREATE TRIGGER lineage_self" -->
@code core/sql/triggers.sql:3-41

Rules about a single row (an allowed reference, a valid name, the fixed item
types that cannot be renamed or deleted) are triggers, so they hold even
during import's later statements and every edit.

## Names follow the taxonomy's validator {#names}

<!-- at core/sql/triggers.sql from "-- A name uses only" until "-- The fixed item types" -->
@code core/sql/triggers.sql:17-25

The taxonomy repository lints its file with a Spectral ruleset. Its
no-special-characters rule is an error there, so it is a hard rule here: a
name uses only `0-9`, `A-Z`, `a-z` and `_`, on create and on rename.

<!-- at core/sql/checks.sql from "-- check: name_characters" until "-- check: oneof_objects" -->
@code core/sql/checks.sql:291-297

The triggers exist only after import's bulk load, so a check finds such names
in a file that is opened.

<!-- at core/sql/checks.sql from "-- check: name_case" until "\u0000" -->
@code core/sql/checks.sql:323-328

Its upper-camel-case rule only warns, so here it is a soft check, with the
validator's own pattern. Every name in the master file passes both. Its
spellcheck of name parts is not run.

# Tests

## Each rule, broken on purpose {#checks-tests}

<!-- at core/test/taxonomy/checks_test.cljs from "(defn ^:async problems-of" until "(test \"unrelated enumerations" -->
@code core/test/taxonomy/checks_test.cljs:29-75

`checks_test` starts from a small file that is clean (power item types, one
narrowing the other's units, and an element). Each test adds the schemas
that break one hard rule and expects exactly that rule's problem, on the
schema it names, and nothing else: so a rule that fires too widely fails as
surely as one that never fires. The name rules have a test of their own: one
name with a `-`, one in lower camel case, one with an acronym and a digit.

## Round trips {#roundtrip}

<!-- at core/test/taxonomy/roundtrip_test.cljs from "(test \"the master file is canonical" until "(test \"the export keeps" -->
@code core/test/taxonomy/roundtrip_test.cljs:18-22

The master file imports with no hard problems and exports byte for byte.

<!-- at core/test/taxonomy/roundtrip_test.cljs from "(test \"property: the export does not depend" until "(test \"property: any description" -->
@code core/test/taxonomy/roundtrip_test.cljs:95-113

Properties sample canonical files from the taxonomy, shuffle the order of
everything in a file, and put arbitrary text in descriptions, and the round
trip must hold for each.

<!-- at core/test/taxonomy/sugar_test.cljs from "(test \"property: sugar and desugar" until ";; The two forms accept" -->
@code core/test/taxonomy/sugar_test.cljs:49-61

Sugar and desugar are inverses, key order included, on any taxonomy a random
sequence of edits makes.

<!-- at core/test/taxonomy/sugar_test.cljs from "(test \"the sugared and core forms accept" until ";; Each rule's condition" -->
@code core/test/taxonomy/sugar_test.cljs:92-108

And the two forms mean the same: for every schema, its examples and every
value one step from them (a key left out, a value replaced) pass or fail
ajv alike under both. A fixture per rule covers each condition's edge.
