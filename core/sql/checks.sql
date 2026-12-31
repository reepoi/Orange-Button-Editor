-- Rules that span rows. Each check is one query after a "-- check: <name> <hard|soft>" line,
-- returning (name, detail): the schema it names and what is wrong. A hard check adds a third
-- column, why an edit that leads to it is refused: a clause whose subject is that schema,
-- told as what it would be ("would compose 2 basic item types; an element composes exactly
-- one"), since a refused edit leaves nothing wrong. temp.check_scope holds the
-- schemas an edit touched (all of them after import); checks over a lineage also cover every
-- schema below those, through the affected view. The bridge runs them before commit.

-- check: reference_allowed hard
SELECT p.name, r.relation || ' ' || c.name || ' (' || p.kind || ' to ' || c.kind || ')',
       'would refer to ' || c.name || ' by ' || r.relation || ', which a ' || replace(p.kind, '_', ' ')
       || ' cannot do to a ' || replace(c.kind, '_', ' ')
FROM schema_reference r
JOIN temp.check_scope k ON k.id = r.parent_id
JOIN schema p ON p.id = r.parent_id
JOIN schema c ON c.id = r.child_id
WHERE NOT EXISTS (SELECT 1 FROM allowed_reference a
                  WHERE a.parent_kind = p.kind AND a.relation = r.relation AND a.child_kind = c.kind);

-- check: array_items hard
SELECT s.name, 'needs allOf, oneOf or anyOf references, all of one kind',
       'would have no references, or references of more than one kind; an array''s items are all its allOf, oneOf or anyOf references'
FROM schema s JOIN temp.check_scope k ON k.id = s.id
WHERE s.kind = 'array' AND NOT (
  SELECT count(DISTINCT r.relation) = 1 FROM schema_reference r WHERE r.parent_id = s.id);

-- check: object_variants hard
SELECT s.name, 'has both oneOf and anyOf variants; it may have one or the other',
       'would have both oneOf and anyOf variants; an object has one or the other'
FROM schema s JOIN temp.check_scope k ON k.id = s.id
WHERE s.kind = 'object'
  AND EXISTS (SELECT 1 FROM schema_reference r WHERE r.parent_id = s.id AND r.relation = 'oneOf')
  AND EXISTS (SELECT 1 FROM schema_reference r WHERE r.parent_id = s.id AND r.relation = 'anyOf');

-- check: variant_cycle hard
-- An object checks a value against its variants, and each variant against what it inherits.
-- When that leads back to the object (Device oneOf DeviceModule, DeviceModule allOf Device),
-- checking a value never ends. The loop is followed from every object, since the edit that
-- closes one may touch only a schema the lineage passes through; it is reported when the
-- object or a variant on its way is in scope or below a schema that is.
WITH RECURSIVE reach(start, id) AS (
  SELECT r.parent_id, r.child_id FROM schema_reference r
  JOIN schema p ON p.id = r.parent_id AND p.kind = 'object'
  WHERE r.relation IN ('oneOf', 'anyOf')
  UNION
  SELECT reach.start, r.child_id FROM reach
  JOIN lineage l ON l.id = reach.id
  JOIN schema_reference r ON r.parent_id = l.ancestor_id AND r.relation IN ('oneOf', 'anyOf')
  JOIN schema p ON p.id = r.parent_id AND p.kind = 'object')
SELECT s.name, 'is reached again from its variant ' || min(v.name)
       || ', which is or inherits from it, so checking a value would never end',
       'would be reached again from its variant ' || min(v.name)
       || ', which is or inherits from it, so checking a value would never end'
FROM reach
JOIN lineage l ON l.id = reach.id AND l.ancestor_id = reach.start
JOIN schema s ON s.id = reach.start
JOIN schema v ON v.id = reach.id
WHERE reach.start IN (SELECT id FROM temp.affected)
   OR EXISTS (SELECT 1 FROM reach r2 JOIN temp.affected a ON a.id = r2.id WHERE r2.start = reach.start)
GROUP BY s.id;

-- check: element_basic_item_type hard
SELECT s.name, 'composes ' || count(f.name) || ' basic item types; it needs exactly one',
       'would compose ' || count(f.name) || ' basic item types; an element composes exactly one'
FROM temp.affected a
JOIN schema s ON s.id = a.id AND s.kind = 'element'
LEFT JOIN lineage l ON l.id = s.id
LEFT JOIN schema t ON t.id = l.ancestor_id
LEFT JOIN fixed_item_type f ON f.name = t.name AND f.role = 'basic'
GROUP BY s.id
HAVING count(f.name) <> 1;

-- check: allof_cycle hard
SELECT s.name, 'is its own ancestor through ' || t.name, 'would be its own ancestor, through ' || t.name
FROM temp.affected a
JOIN lineage l ON l.id = a.id AND l.ancestor_id <> l.id
JOIN lineage back ON back.id = l.ancestor_id AND back.ancestor_id = l.id
JOIN schema s ON s.id = l.id
JOIN schema t ON t.id = l.ancestor_id
UNION ALL  -- composing itself adds no lineage row, since every schema is its own ancestor
SELECT s.name, 'composes itself', 'would compose itself'
FROM schema_reference r
JOIN temp.check_scope k ON k.id = r.parent_id
JOIN schema s ON s.id = r.parent_id
WHERE r.relation = 'allOf' AND r.child_id = r.parent_id AND s.kind <> 'array';

-- check: type_agreement hard
SELECT s.name, p.prop || ' is declared with ' || count(DISTINCT p.json_type || p.is_array)
       || ' different types in its lineage',
       'would get ' || count(DISTINCT p.json_type || p.is_array) || ' different types for ' || p.prop
       || ' from the item types it composes; they must agree'
FROM temp.affected a
JOIN schema s ON s.id = a.id
JOIN lineage l ON l.id = a.id
JOIN item_type_property p ON p.item_type_id = l.ancestor_id
GROUP BY s.id, p.prop
HAVING count(DISTINCT p.json_type || p.is_array) > 1;

-- check: format_pattern hard
SELECT s.name, p.prop || ' has more than one format or pattern in its lineage',
       'would get more than one format or pattern for ' || p.prop
       || ' from the item types it composes; it may have one'
FROM temp.affected a
JOIN schema s ON s.id = a.id
JOIN lineage l ON l.id = a.id
JOIN item_type_property p ON p.item_type_id = l.ancestor_id
GROUP BY s.id, p.prop
HAVING count(DISTINCT p.format) > 1 OR count(DISTINCT p.pattern) > 1
    OR (count(p.format) > 0 AND count(p.pattern) > 0);

-- check: time_format hard
-- StartTime and EndTime are moments, so every declaration of one is a date-time
SELECT s.name, p.prop || ' is not a date-time',
       'would declare ' || p.prop || ' as something other than a string of format date-time'
FROM item_type_property p
JOIN temp.check_scope k ON k.id = p.item_type_id
JOIN schema s ON s.id = p.item_type_id
WHERE p.prop IN ('StartTime', 'EndTime')
  AND NOT (p.json_type = 'string' AND p.is_array = 0 AND p.format IS 'date-time');

-- check: enum_compatible hard
-- A descendant offers only enumeration constants its ancestor has, and two unrelated item types in one
-- lineage have nested enumerations. The message names a constant that does not fit.
WITH e AS (
  SELECT DISTINCT l.id, l.ancestor_id AS t, o.field
  FROM temp.affected a
  JOIN lineage l ON l.id = a.id
  JOIN enum_const o ON o.schema_id = l.ancestor_id),
x AS (  -- t1 has an enumeration constant t2 lacks: extra, the first of them
  SELECT * FROM (
    SELECT DISTINCT p.id, p.field, p.t AS t1, q.t AS t2,
      (SELECT min(o.const) FROM enum_const o
       WHERE o.schema_id = p.t AND o.field = p.field
         AND NOT EXISTS (SELECT 1 FROM enum_const k
                         WHERE k.schema_id = q.t AND k.field = o.field AND k.const = o.const)) AS extra
    FROM e p JOIN e q ON q.id = p.id AND q.field = p.field AND q.t <> p.t)
  WHERE extra IS NOT NULL)
SELECT s.name,
  CASE WHEN EXISTS (SELECT 1 FROM lineage d WHERE d.id = x.t1 AND d.ancestor_id = x.t2)
    THEN CASE WHEN s.id = x.t1 THEN 'offers ' ELSE 'gets from ' || t1.name || ' ' END
         || x.field || ' enumeration constant ' || x.extra || ', which ' || t2.name || ' does not offer: '
         || t1.name || ' builds on ' || t2.name || ', so it can only narrow its enumeration'
    ELSE 'cannot compose both ' || t1.name || ' and ' || t2.name || ': their ' || x.field
         || ' enumerations differ (' || t1.name || ' has ' || x.extra || ', ' || t2.name || ' has '
         || y.extra || '), and one list must contain the other'
  END,
  CASE WHEN EXISTS (SELECT 1 FROM lineage d WHERE d.id = x.t1 AND d.ancestor_id = x.t2)
    THEN CASE WHEN s.id = x.t1 THEN 'would offer ' ELSE 'would get from ' || t1.name || ' ' END
         || x.field || ' enumeration constant ' || x.extra || ', which ' || t2.name || ' does not offer: '
         || t1.name || ' builds on ' || t2.name || ', so it can only narrow its enumeration'
    ELSE 'would compose both ' || t1.name || ' and ' || t2.name || ', whose ' || x.field
         || ' enumerations differ (' || t1.name || ' has ' || x.extra || ', ' || t2.name || ' has '
         || y.extra || '); one list must contain the other'
  END
FROM x
JOIN schema s ON s.id = x.id
JOIN schema t1 ON t1.id = x.t1
JOIN schema t2 ON t2.id = x.t2
LEFT JOIN x y ON y.id = x.id AND y.field = x.field AND y.t1 = x.t2 AND y.t2 = x.t1
WHERE EXISTS (SELECT 1 FROM lineage d WHERE d.id = x.t1 AND d.ancestor_id = x.t2)
   OR (NOT EXISTS (SELECT 1 FROM lineage d WHERE d.id = x.t2 AND d.ancestor_id = x.t1)
       AND x.t1 < x.t2
       AND y.id IS NOT NULL);

-- check: no_primitives hard
-- An item type says something of its value: it declares a primitive or composes an item type.
SELECT s.name, 'declares no primitives and composes no item type',
       'would declare no primitives and compose no item type; an item type does at least one'
FROM schema s JOIN temp.check_scope k ON k.id = s.id
WHERE s.kind = 'item_type'
  AND NOT EXISTS (SELECT 1 FROM item_type_property p WHERE p.item_type_id = s.id)
  AND NOT EXISTS (SELECT 1 FROM schema_reference r WHERE r.parent_id = s.id AND r.relation = 'allOf');

-- check: enum_const_field hard
-- An item type declares the field it enumerates itself, also when it inherits it. A property a
-- constant constrains is declared in the lineage and is a string. An array field's enumeration constants are bare values in
-- items.oneOf, which have no place for validators, so they constrain nothing.
SELECT s.name, o.field || ' is enumerated but not declared by the item type itself',
       'would have enumeration constants for ' || o.field || ' without declaring ' || o.field || ' itself'
FROM temp.affected a
JOIN schema s ON s.id = a.id
JOIN enum_const o ON o.schema_id = a.id
WHERE NOT EXISTS (SELECT 1 FROM item_type_property p
                  WHERE p.item_type_id = a.id AND p.prop = o.field)
GROUP BY s.id, o.field
UNION ALL
SELECT s.name, q.prop || ', constrained by enumeration constant ' || q.const || ', is not a declared string',
       'would constrain ' || q.prop || ' by enumeration constant ' || q.const || ', though ' || q.prop
       || ' is not a declared string'
FROM temp.affected a
JOIN schema s ON s.id = a.id
JOIN enum_const_prop q ON q.schema_id = a.id
WHERE NOT EXISTS (SELECT 1 FROM lineage l JOIN item_type_property p
                  ON p.item_type_id = l.ancestor_id AND p.prop = q.prop
                  WHERE l.id = a.id AND p.json_type = 'string')
UNION ALL
SELECT DISTINCT s.name, q.field || ' is an array, so its enumeration constant ' || q.const
                || ' cannot constrain ' || q.prop,
       'would constrain ' || q.prop || ' by enumeration constant ' || q.const || ' of ' || q.field
       || ', though an array''s enumeration constants constrain nothing'
FROM temp.affected a
JOIN schema s ON s.id = a.id
JOIN enum_const_prop q ON q.schema_id = a.id
WHERE EXISTS (SELECT 1 FROM lineage l JOIN item_type_property p
              ON p.item_type_id = l.ancestor_id AND p.prop = q.field
              WHERE l.id = a.id AND p.is_array = 1);

-- check: one_enumerated_field hard
-- An item type's oneOf lists the constants of one field. JSON Schema's oneOf needs exactly
-- one entry to match, so with enumeration constants on both Unit and Value no instance could be valid.
-- An array field's enumeration constants live in its own items.oneOf and do not count.
SELECT s.name, 'enumerates both ' || group_concat(DISTINCT o.field) || ' in one oneOf',
       'would have enumerations for both ' || replace(group_concat(DISTINCT o.field), ',', ' and ')
       || '; an item type has an enumeration for one primitive'
FROM temp.check_scope k
JOIN schema s ON s.id = k.id
JOIN enum_const o ON o.schema_id = s.id
WHERE NOT EXISTS (SELECT 1 FROM item_type_property p
                  WHERE p.item_type_id = s.id AND p.prop = o.field AND p.is_array = 1)
GROUP BY s.id
HAVING count(DISTINCT o.field) > 1;

-- check: enum_const_props_agree hard
-- An enumeration constant's constraints match the same constant's in every ancestor, and a property with a
-- format or pattern in the lineage takes no per-constant one.
WITH mine AS (
  SELECT a.id, anc.ancestor_id AS t, q.field, q.const, q.prop, q.format, q.pattern
  FROM temp.affected a
  JOIN lineage anc ON anc.id = a.id
  JOIN enum_const_prop q ON q.schema_id = anc.ancestor_id),
shared AS (  -- enumeration constants a schema shares with one of its ancestors
  SELECT DISTINCT a.id, l.ancestor_id AS t, o.field, o.const
  FROM temp.affected a
  JOIN lineage l ON l.id = a.id AND l.ancestor_id <> a.id
  JOIN enum_const o ON o.schema_id = a.id
  JOIN enum_const k ON k.schema_id = l.ancestor_id AND k.field = o.field AND k.const = o.const)
SELECT s.name, sh.field || ' ' || sh.const || ' is constrained differently in ' || t.name,
       'would constrain ' || sh.field || ' enumeration constant ' || sh.const || ' differently from ' || t.name
       || ', which it builds on'
FROM shared sh
JOIN schema s ON s.id = sh.id
JOIN schema t ON t.id = sh.t
WHERE EXISTS (
  SELECT prop, format, pattern FROM enum_const_prop
  WHERE schema_id = sh.id AND field = sh.field AND const = sh.const
  EXCEPT
  SELECT prop, format, pattern FROM enum_const_prop
  WHERE schema_id = sh.t AND field = sh.field AND const = sh.const)
OR EXISTS (
  SELECT prop, format, pattern FROM enum_const_prop
  WHERE schema_id = sh.t AND field = sh.field AND const = sh.const
  EXCEPT
  SELECT prop, format, pattern FROM enum_const_prop
  WHERE schema_id = sh.id AND field = sh.field AND const = sh.const)
UNION ALL
SELECT s.name, m.prop || ' has a format or pattern, so '
                || CASE WHEN count(DISTINCT m.const) > 1 THEN 'enumeration constants ' ELSE 'enumeration constant ' END
                || replace(group_concat(DISTINCT m.const), ',', ', ') || ' cannot add one',
       'would constrain ' || m.prop || ' both by a format or pattern and by '
       || CASE WHEN count(DISTINCT m.const) > 1 THEN 'enumeration constants ' ELSE 'enumeration constant ' END
       || replace(group_concat(DISTINCT m.const), ',', ', ')
       || '; ' || m.prop || ' may have one or the other'
FROM mine m
JOIN schema s ON s.id = m.id
WHERE EXISTS (SELECT 1 FROM lineage l JOIN item_type_property p
              ON p.item_type_id = l.ancestor_id AND p.prop = m.prop
              WHERE l.id = m.id AND (p.format IS NOT NULL OR p.pattern IS NOT NULL))
GROUP BY s.id, m.prop;

-- check: const_value hard
-- Every const has its property's type and matches its format or pattern, in every schema
-- that inherits the enumeration constant: composing an item type can add a format the constant breaks.
WITH decl AS (
  SELECT a.id AS x, o.schema_id AS owner, o.field, o.const, p.json_type,
         max(p.format) AS format, max(p.pattern) AS pattern
  FROM temp.affected a
  JOIN lineage lo ON lo.id = a.id
  JOIN enum_const o ON o.schema_id = lo.ancestor_id
  JOIN lineage l ON l.id = a.id
  JOIN item_type_property p ON p.item_type_id = l.ancestor_id AND p.prop = o.field
  GROUP BY a.id, o.schema_id, o.field, o.const),
judged AS (
  SELECT d.*, CASE
    WHEN instr(CASE d.json_type WHEN 'string' THEN ',text,' WHEN 'number' THEN ',integer,real,'
                                WHEN 'integer' THEN ',integer,' WHEN 'boolean' THEN ',true,false,'
               END, ',' || json_type(d.const) || ',') = 0
      THEN ' is not of type ' || d.json_type
    WHEN d.format IS NOT NULL AND NOT format_ok(d.format, d.const ->> '$')
      THEN ' does not have format ' || d.format
    WHEN d.pattern IS NOT NULL AND NOT regexp(d.pattern, d.const ->> '$')
      THEN ' does not match ' || d.pattern
  END AS problem
  FROM decl d)
SELECT s.name, j.field || ' ' || j.const
       || CASE WHEN j.owner <> j.x THEN ' (from ' || o.name || ')' ELSE '' END || j.problem,
       'would offer ' || j.field || ' enumeration constant ' || j.const
       || CASE WHEN j.owner <> j.x THEN ' (from ' || o.name || ')' ELSE '' END || ', which' || j.problem
FROM judged j JOIN schema s ON s.id = j.x JOIN schema o ON o.id = j.owner
WHERE j.problem IS NOT NULL;

-- check: name_characters hard
-- An opened file may hold names the triggers would refuse: the taxonomy's validator allows
-- only 0-9, A-Z, a-z and _ (its no-special-characters rule)
SELECT s.name, 'uses characters other than letters, digits and "_"',
       'would use characters other than letters, digits and "_"'
FROM schema s JOIN temp.check_scope k ON k.id = s.id
WHERE NOT regexp('^[0-9A-Za-z_]+$', s.name);

-- check: oneof_objects soft
-- No object requires a member, so a value that matches one of two objects matches the
-- other too, and oneOf, which wants exactly one, fails for every value
SELECT p.name, 'lists ' || count(*) || ' objects under oneOf, but objects require no members, '
       || 'so a value that matches one matches the others too and fails oneOf; anyOf is likely meant'
FROM schema_reference r
JOIN temp.check_scope k ON k.id = r.parent_id
JOIN schema p ON p.id = r.parent_id
JOIN schema c ON c.id = r.child_id AND c.kind = 'object'
WHERE r.relation = 'oneOf'
GROUP BY p.id
HAVING count(*) > 1;

-- check: unused soft
SELECT s.name, 'is used by no other schema'
FROM schema s JOIN temp.check_scope k ON k.id = s.id
WHERE s.kind IN ('element', 'item_type')
  AND NOT EXISTS (SELECT 1 FROM schema_reference r WHERE r.child_id = s.id);

-- check: empty_description soft
SELECT s.name, 'has no description'
FROM schema s JOIN temp.check_scope k ON k.id = s.id
WHERE s.description = '';

-- check: name_case soft
-- The taxonomy's validator warns of a name that is not upper camel case with all-caps
-- acronyms (its upper-camel-case-with-all-caps-acronyms rule), with the same pattern
SELECT s.name, 'is not upper camel case: it should start with a capital letter or a digit'
FROM schema s JOIN temp.check_scope k ON k.id = s.id
WHERE NOT regexp('^[0-9A-Z][a-z0-9_]*([A-Z]+[a-z0-9_]*)*$', s.name);
