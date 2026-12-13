-- Tables of the taxonomy model. Triggers live in triggers.sql and are created after
-- import's bulk load, so the load does not pay for them row by row.

PRAGMA foreign_keys = ON;

-- One row per entry in components.schemas
CREATE TABLE schema (
  id          INTEGER PRIMARY KEY,
  name        TEXT NOT NULL UNIQUE,
  kind        TEXT NOT NULL CHECK (kind IN ('array', 'object', 'element', 'item_type')),
  description TEXT NOT NULL DEFAULT '',  -- always exported, even when empty
  usage_tips  TEXT NOT NULL DEFAULT '',  -- x-ob-usage-tips; always exported, even when empty
  deprecated  INTEGER NOT NULL DEFAULT 0 CHECK (deprecated IN (0, 1))
                                        -- exported as deprecated: true, and left out when 0
);

-- Which schemas a schema contains: one row per $ref
CREATE TABLE schema_reference (
  parent_id INTEGER NOT NULL REFERENCES schema(id) ON DELETE CASCADE,
  child_id  INTEGER NOT NULL REFERENCES schema(id) ON DELETE CASCADE,
  relation  TEXT NOT NULL CHECK (relation IN ('allOf', 'oneOf', 'anyOf', 'properties', 'items')),
  -- no ordinal: export orders references by the reference order rules
  PRIMARY KEY (parent_id, relation, child_id)
);
CREATE INDEX schema_reference_child ON schema_reference(child_id, relation);

-- The (parent kind, relation, child kind) triples a reference may have
CREATE TABLE allowed_reference (
  parent_kind TEXT,
  relation    TEXT,
  child_kind  TEXT,
  PRIMARY KEY (parent_kind, relation, child_kind)
);
INSERT INTO allowed_reference VALUES
  ('element',   'allOf',      'item_type'),  -- basic item type first, then the others
  ('item_type', 'allOf',      'item_type'),  -- item types compose other item types
  ('object',    'allOf',      'object'),     -- inheritance
  ('object',    'properties', 'element'),
  ('object',    'properties', 'array'),
  ('object',    'properties', 'object'),
  ('object',    'oneOf',      'object'),     -- variants: oneOf: [$ref, ...] beside its allOf
  ('object',    'anyOf',      'object'),     -- variants: anyOf: [$ref, ...]
  ('array',     'items',      'element'),    -- items: {$ref}
  ('array',     'items',      'object'),
  ('array',     'allOf',      'element'),    -- items: {allOf: [$ref, ...]}
  ('array',     'allOf',      'object'),
  ('array',     'oneOf',      'element'),    -- items: {oneOf: [$ref, ...]}
  ('array',     'oneOf',      'object'),
  ('array',     'anyOf',      'element'),    -- items: {anyOf: [$ref, ...]}
  ('array',     'anyOf',      'object');

-- Item types the ordering rule and validation know by name (design guide section 5)
CREATE TABLE fixed_item_type (
  name TEXT PRIMARY KEY,
  role TEXT NOT NULL CHECK (role IN ('basic', 'time_interval'))
);
INSERT INTO fixed_item_type VALUES
  ('StringItemType', 'basic'), ('NumberItemType', 'basic'),
  ('IntegerItemType', 'basic'), ('BooleanItemType', 'basic'),
  ('StringArrayItemType', 'basic'), ('NumberArrayItemType', 'basic'),
  ('IntegerArrayItemType', 'basic'), ('BooleanArrayItemType', 'basic'),
  ('TimeIntervalItemType', 'time_interval');

-- Item types: the primitives they declare
CREATE TABLE item_type_property (
  item_type_id INTEGER NOT NULL REFERENCES schema(id) ON DELETE CASCADE,
  prop         TEXT NOT NULL
               CHECK (prop IN ('Value', 'Unit', 'Decimals', 'Precision', 'StartTime', 'EndTime')),
  json_type    TEXT NOT NULL CHECK (json_type IN ('string', 'number', 'integer', 'boolean')),
                                 -- the value's type; for an array, the type of its items
  is_array     INTEGER NOT NULL DEFAULT 0 CHECK (is_array IN (0, 1)),
  format       TEXT,             -- e.g. 'date', 'date-time'
  pattern      TEXT,             -- a regular expression the value must match
  unique_items INTEGER NOT NULL DEFAULT 0 CHECK (unique_items IN (0, 1)),
  required     INTEGER NOT NULL DEFAULT 0 CHECK (required IN (0, 1)),
  CHECK (is_array OR NOT unique_items),  -- uniqueItems only on arrays
  CHECK (format IS NULL OR pattern IS NULL),  -- a format or a pattern, not both
  CHECK (json_type = 'string' OR (format IS NULL AND pattern IS NULL)),
  PRIMARY KEY (item_type_id, prop)
);

-- Enumeration entries: oneOf on an item type, or items.oneOf when the property is an array
CREATE TABLE enum_option (
  schema_id   INTEGER NOT NULL REFERENCES schema(id) ON DELETE CASCADE,
  field       TEXT NOT NULL CHECK (field IN ('Value', 'Unit')),
  const       TEXT NOT NULL CHECK (json_valid(const)),  -- JSON, so its type is kept
  title       TEXT NOT NULL DEFAULT '',  -- always exported, even when empty
  description TEXT NOT NULL DEFAULT '',
  PRIMARY KEY (schema_id, field, const)  -- exported sorted by const
);

-- What an enum option requires of another property of the same item type,
-- e.g. Unit = 'LEI' requires Value to match ^[0-9A-Za-z]{20}$
CREATE TABLE enum_option_prop (
  schema_id INTEGER NOT NULL,
  field     TEXT NOT NULL,   -- the option's property, e.g. 'Unit'
  const     TEXT NOT NULL,   -- the option, e.g. '"LEI"'
  prop      TEXT NOT NULL,   -- the property it constrains, e.g. 'Value'
  format    TEXT,
  pattern   TEXT,
  CHECK (prop <> field),
  CHECK (format IS NULL OR pattern IS NULL),
  CHECK (format IS NOT NULL OR pattern IS NOT NULL),
  PRIMARY KEY (schema_id, field, const, prop),
  FOREIGN KEY (schema_id, field, const) REFERENCES enum_option
    ON DELETE CASCADE ON UPDATE CASCADE
);

-- Escape hatch: any key the importer does not model, kept verbatim
CREATE TABLE unmodelled (
  schema_id INTEGER NOT NULL REFERENCES schema(id) ON DELETE CASCADE,
  json_path TEXT NOT NULL,   -- a path into the schema's JSON as exported, e.g. '$.allOf[0].x-ob-foo'
  value     TEXT NOT NULL CHECK (json_valid(value)),
  PRIMARY KEY (schema_id, json_path)
);

-- Document-level fields: every top-level key except components
CREATE TABLE document_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL CHECK (json_valid(value)));

-- Undo and change history
CREATE TABLE edit_log (
  seq     INTEGER PRIMARY KEY,
  edit    TEXT NOT NULL,  -- the applied Edit, as JSON
  inverse TEXT NOT NULL,  -- the Edit that undoes it, as JSON
  undone  INTEGER NOT NULL DEFAULT 0
);

-- Every schema a schema composes or inherits through allOf, at any depth, including itself
-- (arrays excluded: their allOf is inside items). Kept by the lineage_* triggers.
CREATE TABLE lineage (
  id          INTEGER NOT NULL REFERENCES schema(id) ON DELETE CASCADE,
  ancestor_id INTEGER NOT NULL REFERENCES schema(id) ON DELETE CASCADE,
  PRIMARY KEY (id, ancestor_id)
) WITHOUT ROWID;
CREATE INDEX lineage_ancestor ON lineage(ancestor_id, id);
