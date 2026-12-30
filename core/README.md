# Taxonomy core

The SQLite model of the Orange Button taxonomy, shared by the editor's bridge, CI and tests:
tables, import, export and the rules checked at edit time. Written in
[squint](https://github.com/squint-cljs/squint); the design is in the design doc
("Orange Button Taxonomy Editor: Elm rewrite design doc").

```
sql/schema.sql     tables
sql/import.sql     the staged YAML document to rows
sql/triggers.sql   per-row rules and lineage upkeep, created after import's bulk load
sql/checks.sql     rules that span rows, run before an edit commits and after import
src/taxonomy/      db (connection, SQL functions), import, export, checks,
                   edit (apply with commit checks, inverse, undo and redo), diff and
                   changelog, example (seeded random instances), queries (what the
                   editor's panels show)
test/taxonomy/     example tests and fast-check properties
```

```sh
npm install
npm test                                  # 30 cases per property, fixed seed
FC_RUNS=2000 FC_SEED=random npm test      # a longer run with a fresh seed
npm run roundtrip -- ../Master-OB-OpenAPI.yaml out.yaml   # import, report problems, export
```

`npm run build` compiles to `out/` and embeds `sql/*.sql` as strings in
`out/taxonomy/sql_files.mjs`, so the same SQL runs in Node and in the browser bundle.
