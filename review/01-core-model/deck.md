# The tables

## One row per schema {#schema}

@code core/sql/schema.sql::schema

Every entry in `components.schemas` is one row of `schema`, with one of four
kinds: element, object, array or item type. The kind is fixed for life (a
trigger refuses changing it); the diff turns a kind change into a delete and
a create. Description and usage tips are never NULL: export always writes
them. `deprecated` is 0 or 1; export writes `deprecated: true` right after the
description, where the kind keeps its metadata, and leaves the key out when
it is 0, so no schema says `deprecated: false`.

## Every $ref is a reference row {#references}

<!-- at core/sql/schema.sql from "-- Which schemas a schema contains" until "-- Item types the ordering" -->
@code core/sql/schema.sql:17-48

One table holds every reference, whatever its shape in YAML (`allOf`, object
members, `items`, `items.oneOf`...), as `(parent, relation, child)`. "Used by",
rename and cycle checks are then single queries. `allowed_reference` lists
the triples a reference may have; a trigger and a check enforce it.

## Item types: primitives, options, constraints {#item-types}

<!-- at core/sql/schema.sql from "-- Item types: the primitives" until "-- Escape hatch" -->
@code core/sql/schema.sql:62-105

An item type declares primitives (`Value`, `Unit`, `Decimals`, ...), each with
a JSON type, an optional format or pattern, array and required flags
(`item_type_property`). It may enumerate one field (`enum_option`, its
`oneOf`), and an option may constrain another primitive (`enum_option_prop`:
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
@code core/sql/triggers.sql:41-80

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
then loads it in one transaction. If anything cannot be represented (a schema
of no kind, a dangling `$ref`) it throws and nothing is kept. The result
carries a full check's problems, which the app shows as markers.

@code core/src/taxonomy/import.cljs::load-rows!

The load itself, in one transaction.

## The transform is SQL {#import-sql}

The whole document is staged as one JSON value, and `import.sql` turns it
into rows with SQLite's JSON functions.

<!-- at core/sql/import.sql from "-- Classify" until "-- The part of each schema" -->
@code core/sql/import.sql:17-35

Classifying a schema's kind is the interesting part: an item type's own
`allOf` part has no `type`, which tells it apart from an object's or array's
inline part.

<!-- at core/sql/import.sql from "-- References, by name first" until "-- lineage in one pass" -->
@code core/sql/import.sql:59-92

References are loaded by name, then resolved to ids. Triggers are created
after the bulk load, so the load does not pay for them row by row.

## Nothing is lost {#sweep}

Any key the importer does not model is kept verbatim in `unmodelled`, at its
JSON path, and export puts it back if its place still exists.

@code core/src/taxonomy/import.cljs::known-paths

The paths each kind knows, with property names written as `*` and list
positions as `[]`.

@code core/src/taxonomy/import.cljs::sweep

`sweep` walks a schema body against them. Today's file has no such keys; the
escape hatch is for files that do.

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

Options by const.

# Rules

## Rules that span rows are SQL checks {#checks}

<!-- at core/sql/checks.sql from "-- Rules that span rows" until "-- check: array_items" -->
@code core/sql/checks.sql:1-13

Each rule in `checks.sql` is one query after a `-- check: <name> <hard|soft>`
line, returning the schema it names and what is wrong. Hard problems refuse
an edit; soft ones are warnings.

@code core/src/taxonomy/checks.cljs::checks

`checks` parses the file.

@code core/src/taxonomy/checks.cljs::run

`run` fills `temp.check_scope` with the schemas an edit touched, and rules
about lineage also cover everything below them through the `affected` view.

## A rule, for example {#enum-compatible}

<!-- at core/sql/checks.sql from "-- check: enum_compatible" until "-- check: option_field" -->
@code core/sql/checks.sql:66-100

Enumerations along a lineage must be compatible: a descendant offers only
options its ancestor has, and two unrelated item types in one lineage (two
item types an element composes) must have nested option sets, so the
narrower set is the one in effect.

## Rules about one row are triggers {#triggers}

<!-- at core/sql/triggers.sql from "-- A reference must match" until "CREATE TRIGGER lineage_self" -->
@code core/sql/triggers.sql:3-40

Rules about a single row (an allowed reference, a valid name, the fixed item
types that cannot be renamed or deleted) are triggers, so they hold even
during import's later statements and every edit.

# Tests

## Round trips {#roundtrip}

<!-- at core/test/taxonomy/roundtrip_test.cljs from "(test \"the master file is canonical" until "(test \"the export keeps" -->
@code core/test/taxonomy/roundtrip_test.cljs:19-23

The master file imports with no hard problems and exports byte for byte.

<!-- at core/test/taxonomy/roundtrip_test.cljs from "(test \"property: the export does not depend" until "(test \"property: any description" -->
@code core/test/taxonomy/roundtrip_test.cljs:97-115

Properties sample canonical files from the taxonomy, shuffle the order of
everything in a file, and put arbitrary text in descriptions, and the round
trip must hold for each.
