-- Import: the staged document to rows. Runs inside the import transaction, after the bridge
-- has created the tables and run  INSERT INTO temp.raw_document VALUES (?1)  with the whole
-- document as JSON. Problems are written to temp.import_problem; the bridge stops the import
-- if any are found. Triggers are created after this script, so the load does not pay for them.

-- Document-level fields. Only the keys the editor models are read, here and in each schema;
-- any other key is dropped.
INSERT INTO document_meta (key, value)
SELECT j.key, d.body -> j.fullkey
FROM temp.raw_document d, json_each(d.body) j
WHERE j.key IN ('openapi', 'info', 'paths', 'servers');

-- Stage: one row per schema
INSERT INTO temp.raw_schema (name, body)
SELECT j.key, j.value
FROM temp.raw_document d, json_each(d.body, '$.components.schemas') j;

-- Classify (see the Background table). A composed item type's own part has no type, which
-- tells it apart from an object's or array's inline part.
UPDATE temp.raw_schema SET kind = CASE
  WHEN body ->> '$.type' = 'object' AND body -> '$.allOf' IS NULL THEN 'item_type'
  WHEN json_type(body, '$.allOf') = 'array' AND body -> '$.type' IS NULL THEN (
    SELECT CASE
      WHEN count(*) = 0 THEN 'element'
      WHEN count(*) > 1 THEN NULL
      WHEN max(a.value ->> '$.type') = 'object' THEN 'object'
      WHEN max(a.value ->> '$.type') = 'array' THEN 'array'
      WHEN max(a.value -> '$.type') IS NULL THEN 'item_type'
    END
    FROM json_each(body, '$.allOf') a
    WHERE a.value -> '$."$ref"' IS NULL)
END;

INSERT INTO temp.import_problem (rule, name, detail)
SELECT 'classify', name, 'matches none of the four kinds'
FROM temp.raw_schema WHERE kind IS NULL;

-- The part of each schema that holds its own structure: the whole body for a top-level item
-- type, the one allOf entry without $ref otherwise (none for an element)
CREATE TEMP VIEW part AS
SELECT r.name, r.kind, r.body AS top,
  CASE WHEN r.body -> '$.allOf' IS NULL THEN r.body
       ELSE (SELECT a.value FROM json_each(r.body, '$.allOf') a WHERE a.value -> '$."$ref"' IS NULL)
  END AS own
FROM temp.raw_schema r
WHERE r.kind IS NOT NULL;

-- Metadata is at the top level in the core form
INSERT INTO schema (name, kind, description, usage_tips, deprecated)
SELECT name, kind,
  coalesce(top ->> '$.description', ''),
  coalesce(top ->> '$."x-ob-usage-tips"', ''),
  -- deprecated: false is the same as no key, and export leaves it out
  json_type(top, '$.deprecated') IS 'true'
FROM part
ORDER BY name;

-- References, by name first so a dangling $ref can be reported. member is the name an object's
-- member has.
CREATE TEMP TABLE raw_reference (parent TEXT, relation TEXT, ref TEXT, member TEXT);

INSERT INTO temp.raw_reference (parent, relation, ref)  -- allOf entries of elements, item types and objects
SELECT p.name, 'allOf', a.value ->> '$."$ref"'
FROM part p, json_each(p.top, '$.allOf') a
WHERE p.kind <> 'array' AND a.value -> '$."$ref"' IS NOT NULL;

INSERT INTO temp.raw_reference  -- object members
SELECT p.name, 'properties', m.value ->> '$."$ref"', m.key
FROM part p, json_each(p.own, '$.properties') m
WHERE p.kind = 'object' AND m.value -> '$."$ref"' IS NOT NULL;

INSERT INTO temp.raw_reference (parent, relation, ref)  -- an object's variants: oneOf | anyOf: [$ref, ...] beside allOf
SELECT p.name, rel.value, v.value ->> '$."$ref"'
FROM part p, json_each('["oneOf","anyOf"]') rel,
     json_each(p.top, '$.' || rel.value) v
WHERE p.kind = 'object' AND v.value -> '$."$ref"' IS NOT NULL;

INSERT INTO temp.raw_reference (parent, relation, ref)  -- items: {allOf | oneOf | anyOf: [$ref, ...]}; one item schema is a one-entry allOf
SELECT p.name, rel.value, i.value ->> '$."$ref"'
FROM part p, json_each('["allOf","oneOf","anyOf"]') rel,
     json_each(p.own, '$.items.' || rel.value) i
WHERE p.kind = 'array' AND i.value -> '$."$ref"' IS NOT NULL;

INSERT INTO temp.import_problem (rule, name, detail)
SELECT 'dangling_ref', r.parent, r.ref
FROM temp.raw_reference r
LEFT JOIN schema c ON '#/components/schemas/' || c.name = r.ref
WHERE c.id IS NULL;

-- A member is named as the schema it refers to. Its name is not kept, and export would write
-- the schema's in its place.
INSERT INTO temp.import_problem (rule, name, detail)
SELECT 'member_name', r.parent, r.member || ' refers to ' || c.name
FROM temp.raw_reference r
JOIN schema c ON '#/components/schemas/' || c.name = r.ref
WHERE r.ref <> '#/components/schemas/' || r.member;

INSERT INTO schema_reference (parent_id, child_id, relation)
SELECT p.id, c.id, r.relation
FROM temp.raw_reference r
JOIN schema p ON p.name = r.parent
JOIN schema c ON '#/components/schemas/' || c.name = r.ref;

-- lineage in one pass; afterwards the lineage_* triggers keep it
INSERT INTO lineage (id, ancestor_id)
WITH RECURSIVE up(id, ancestor_id) AS (
  SELECT id, id FROM schema
  UNION
  SELECT u.id, r.child_id
  FROM up u JOIN schema_reference r ON r.parent_id = u.ancestor_id AND r.relation = 'allOf'
  JOIN schema p ON p.id = r.parent_id AND p.kind <> 'array')
SELECT id, ancestor_id FROM up;

-- Item type primitives. An array's type, format and pattern are those of its items.
INSERT INTO item_type_property
  (item_type_id, prop, json_type, is_array, format, pattern, unique_items, required)
SELECT s.id, m.key,
  CASE WHEN m.value ->> '$.type' = 'array' THEN m.value ->> '$.items.type'
       ELSE m.value ->> '$.type' END,
  m.value ->> '$.type' = 'array',
  coalesce(m.value ->> '$.format', m.value ->> '$.items.format'),
  coalesce(m.value ->> '$.pattern', m.value ->> '$.items.pattern'),
  coalesce(m.value ->> '$.uniqueItems', 0),
  EXISTS (SELECT 1 FROM json_each(p.own, '$.required') q WHERE q.value = m.key)
FROM part p JOIN schema s ON s.name = p.name, json_each(p.own, '$.properties') m
WHERE p.kind = 'item_type';

-- Enumeration constants, with title and description NULL where the file leaves them out
CREATE TEMP TABLE raw_enum_const (schema_id, field, const, title, description, body);

INSERT INTO temp.raw_enum_const  -- oneOf: [{properties: {Field: {const, ...}, Other: {...}}}]
SELECT s.id, f.key, f.value -> '$.const', f.value ->> '$.title', f.value ->> '$.description', o.value
FROM part p JOIN schema s ON s.name = p.name,
     json_each(p.own, '$.oneOf') o, json_each(o.value, '$.properties') f
WHERE p.kind = 'item_type' AND f.value -> '$.const' IS NOT NULL;

INSERT INTO temp.raw_enum_const  -- an array property: items.oneOf: [{const, title, description}]
SELECT s.id, m.key, o.value -> '$.const', o.value ->> '$.title', o.value ->> '$.description', NULL
FROM part p JOIN schema s ON s.name = p.name,
     json_each(p.own, '$.properties') m, json_each(m.value, '$.items.oneOf') o
WHERE p.kind = 'item_type';

INSERT INTO enum_const (schema_id, field, const, title, description)
SELECT schema_id, field, const, coalesce(title, ''), coalesce(description, '')
FROM temp.raw_enum_const
WHERE title IS NOT NULL OR description IS NOT NULL;

-- An enumeration constant with neither title nor description takes those of the same constant in an
-- ancestor (the 20 bare enumeration constants in today's file). Ancestors' constants are inserted above,
-- because the bare enumeration constants are all in item types that compose a parent.
INSERT INTO enum_const (schema_id, field, const, title, description)
SELECT o.schema_id, o.field, o.const, coalesce(a.title, ''), coalesce(a.description, '')
FROM temp.raw_enum_const o
LEFT JOIN enum_const a ON a.rowid = (
  SELECT e.rowid FROM lineage l
  JOIN enum_const e ON e.schema_id = l.ancestor_id AND e.field = o.field AND e.const = o.const
  JOIN schema s ON s.id = e.schema_id
  WHERE l.id = o.schema_id AND l.ancestor_id <> o.schema_id
  ORDER BY s.name LIMIT 1)
WHERE o.title IS NULL AND o.description IS NULL;

-- What an enumeration constant requires of its item type's other properties, by format or
-- pattern; any other requirement is not modelled
INSERT INTO enum_const_prop (schema_id, field, const, prop, format, pattern)
SELECT o.schema_id, o.field, o.const, q.key, q.value ->> '$.format', q.value ->> '$.pattern'
FROM temp.raw_enum_const o, json_each(o.body, '$.properties') q
WHERE o.body IS NOT NULL AND q.key <> o.field
  AND coalesce(q.value ->> '$.format', q.value ->> '$.pattern') IS NOT NULL;
