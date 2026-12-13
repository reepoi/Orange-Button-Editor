# The tables

## One row per schema {#schema}

Every entry in `components.schemas` is one row of `schema`, with one of four
kinds: element, object, array or item type. The kind is fixed for life (a
trigger refuses changing it); the diff turns a kind change into a delete and
a create. Description and usage tips are never NULL: export always writes
them.

<!-- at core/sql/schema.sql from "-- One row per entry" to ");" -->
@code core/sql/schema.sql:6-13

## Every $ref is a reference row {#references}

One table holds every reference, whatever its shape in YAML (`allOf`, object
members, `items`, `items.oneOf`...), as `(parent, relation, child)`. "Used by",
rename and cycle checks are then single queries. `allowed_reference` lists
the triples a reference may have; a trigger and a check enforce it.

<!-- at core/sql/schema.sql from "-- Which schemas a schema contains" until "-- Item types the ordering" -->
@code core/sql/schema.sql:15-46

## Item types: primitives, options, constraints {#item-types}

An item type declares primitives (`Value`, `Unit`, `Decimals`, ...), each with
a JSON type, an optional format or pattern, array and required flags. It may
enumerate one field (`enum_option`, its `oneOf`), and an option may constrain
another primitive (`enum_option_prop`: Unit `LEI` requires Value to match a
pattern). Consts are stored as JSON text, so `3` and `"3"` stay different.

<!-- at core/sql/schema.sql from "-- Item types: the primitives" until "-- Escape hatch" -->
@code core/sql/schema.sql:60-103

## Lineage, kept by triggers {#lineage}

`lineage` holds every (schema, ancestor) pair through `allOf`, including the
schema itself. Almost every rule asks "what does this schema inherit", so it
is a table kept current by triggers instead of a recursive view, which was
about 100 times slower. Removing an edge forgets the ancestors of everything
below the parent and rebuilds them from the edges that remain.

<!-- at core/sql/schema.sql from "-- Every schema a schema composes" to "CREATE INDEX lineage_ancestor" -->
@code core/sql/schema.sql:124-131
<!-- at core/sql/triggers.sql from "CREATE TRIGGER lineage_self" until "\u0000" -->
@code core/sql/triggers.sql:41-80

A property test applies random reference changes and deletes and compares
lineage with its recomputation from scratch:

<!-- at core/test/taxonomy/lineage_test.cljs from "(test \"property: after any sequence" until "\u0000" -->
@code core/test/taxonomy/lineage_test.cljs:24-48

# Import

## From YAML to rows {#import}

`import-yaml` parses the file with the YAML core schema (dates stay strings),
then loads it in one transaction. If anything cannot be represented (a schema
of no kind, a dangling `$ref`) it throws and nothing is kept. The result
carries a full check's problems, which the app shows as markers.

@code core/src/taxonomy/import.cljs::import-yaml
@code core/src/taxonomy/import.cljs::load-rows!

## The transform is SQL {#import-sql}

The whole document is staged as one JSON value, and `import.sql` turns it
into rows with SQLite's JSON functions. Classifying a schema's kind is the
interesting part: an item type's own `allOf` part has no `type`, which tells
it apart from an object's or array's inline part. Triggers are created after
the bulk load, so the load does not pay for them row by row.

<!-- at core/sql/import.sql from "-- Classify" until "-- The part of each schema" -->
@code core/sql/import.sql:17-35
<!-- at core/sql/import.sql from "-- References, by name first" until "-- lineage in one pass" -->
@code core/sql/import.sql:57-90

## Nothing is lost {#sweep}

Any key the importer does not model is kept verbatim in `unmodelled`, at its
JSON path, and export puts it back if its place still exists. `sweep` walks a
schema body against the paths each kind knows, with property names written
as `*` and list positions as `[]`. Today's file has no such keys; the escape
hatch is for files that do.

@code core/src/taxonomy/import.cljs::known-paths
@code core/src/taxonomy/import.cljs::sweep

# Export

## Canonical output {#export}

Export writes the file in one canonical form: schemas by name, references in
the reference order rules (an element's basic item type first, its time
interval last), options by const, keys in the design guide's order. Because
the master file is already canonical, export(import(file)) gives the same
bytes, so a one-word edit is a one-line diff.

@code core/src/taxonomy/export.cljs::document
@code core/src/taxonomy/export.cljs::reference-query
@code core/src/taxonomy/export.cljs::yaml-options

# Rules

## Rules that span rows are SQL checks {#checks}

Each rule in `checks.sql` is one query after a `-- check: <name> <hard|soft>`
line, returning the schema it names and what is wrong. `checks` parses the
file; `run` fills `temp.check_scope` with the schemas an edit touched, and
rules about lineage also cover everything below them through the `affected`
view. Hard problems refuse an edit; soft ones are warnings.

@code core/src/taxonomy/checks.cljs::checks
@code core/src/taxonomy/checks.cljs::run
<!-- at core/sql/checks.sql from "-- Rules that span rows" until "-- check: array_items" -->
@code core/sql/checks.sql:1-13

## A rule, for example {#enum-compatible}

Enumerations along a lineage must be compatible: a descendant offers only
options its ancestor has, and two unrelated item types in one lineage (two
item types an element composes) must have nested option sets, so the
narrower set is the one in effect.

<!-- at core/sql/checks.sql from "-- check: enum_compatible" until "-- check: option_field" -->
@code core/sql/checks.sql:66-91

## Rules about one row are triggers {#triggers}

Rules about a single row (an allowed reference, a valid name, the fixed item
types that cannot be renamed or deleted) are triggers, so they hold even
during import's later statements and every edit.

<!-- at core/sql/triggers.sql from "-- A reference must match" until "CREATE TRIGGER lineage_self" -->
@code core/sql/triggers.sql:3-40

# Tests

## Round trips {#roundtrip}

The master file imports with no hard problems and exports byte for byte.
Properties sample canonical files from the taxonomy, shuffle the order of
everything in a file, and put arbitrary text in descriptions, and the round
trip must hold for each.

<!-- at core/test/taxonomy/roundtrip_test.cljs from "(test \"the master file is canonical" until "(test \"the export keeps" -->
@code core/test/taxonomy/roundtrip_test.cljs:19-23
<!-- at core/test/taxonomy/roundtrip_test.cljs from "(test \"property: the export does not depend" until "(test \"property: any description" -->
@code core/test/taxonomy/roundtrip_test.cljs:64-82
