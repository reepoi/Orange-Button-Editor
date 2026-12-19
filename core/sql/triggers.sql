-- Per-row rules and lineage upkeep. Created after import's bulk load.

-- A reference must match an allowed (parent kind, relation, child kind) triple
CREATE TRIGGER reference_allowed BEFORE INSERT ON schema_reference
WHEN NOT EXISTS (
  SELECT 1 FROM allowed_reference a
  JOIN schema p ON p.id = NEW.parent_id AND p.kind = a.parent_kind
  JOIN schema c ON c.id = NEW.child_id AND c.kind = a.child_kind
  WHERE a.relation = NEW.relation)
BEGIN SELECT RAISE(ABORT, 'reference not allowed between these kinds'); END;

-- A schema's kind is fixed once it exists: references and rows depend on it
CREATE TRIGGER schema_kind_fixed BEFORE UPDATE OF kind ON schema
WHEN NEW.kind <> OLD.kind
BEGIN SELECT RAISE(ABORT, 'a schema''s kind cannot change'); END;

-- A name uses only 0-9, A-Z, a-z and _, as the taxonomy's validator requires (its
-- no-special-characters rule, an error there)
CREATE TRIGGER schema_name_valid BEFORE INSERT ON schema
WHEN NOT regexp('^[0-9A-Za-z_]+$', NEW.name)
BEGIN SELECT RAISE(ABORT, 'a name may use only letters, digits and "_"'); END;

CREATE TRIGGER schema_rename_valid BEFORE UPDATE OF name ON schema
WHEN NOT regexp('^[0-9A-Za-z_]+$', NEW.name)
BEGIN SELECT RAISE(ABORT, 'a name may use only letters, digits and "_"'); END;

-- The fixed item types (basic types and TimeIntervalItemType) are known by name
CREATE TRIGGER fixed_item_type_kind BEFORE INSERT ON schema
WHEN NEW.kind <> 'item_type' AND NEW.name IN (SELECT name FROM fixed_item_type)
BEGIN SELECT RAISE(ABORT, 'this name is reserved for a fixed item type'); END;

CREATE TRIGGER fixed_item_type_rename BEFORE UPDATE OF name ON schema
WHEN NEW.name <> OLD.name
 AND (OLD.name IN (SELECT name FROM fixed_item_type) OR NEW.name IN (SELECT name FROM fixed_item_type))
BEGIN SELECT RAISE(ABORT, 'fixed item types cannot be renamed, and their names are reserved'); END;

CREATE TRIGGER fixed_item_type_delete BEFORE DELETE ON schema
WHEN OLD.name IN (SELECT name FROM fixed_item_type)
BEGIN SELECT RAISE(ABORT, 'fixed item types cannot be deleted'); END;

-- lineage: every schema is its own ancestor
CREATE TRIGGER lineage_self AFTER INSERT ON schema
BEGIN INSERT INTO lineage VALUES (NEW.id, NEW.id); END;

-- Adding an allOf edge: everything below the parent gains everything above the child
CREATE TRIGGER lineage_add AFTER INSERT ON schema_reference
WHEN NEW.relation = 'allOf' AND (SELECT kind FROM schema WHERE id = NEW.parent_id) <> 'array'
BEGIN
  INSERT OR IGNORE INTO lineage
  SELECT d.id, a.ancestor_id FROM lineage d JOIN lineage a ON a.id = NEW.child_id
  WHERE d.ancestor_id = NEW.parent_id;
END;

-- Removing an edge: forget the ancestors of everything below the parent, then rebuild them
-- from the edges that remain. "Below" follows the remaining edges, not lineage or schema, so
-- it also works when the edge goes because its parent is being deleted (a cascade).
CREATE TRIGGER lineage_remove AFTER DELETE ON schema_reference
WHEN OLD.relation = 'allOf' AND (SELECT kind FROM schema WHERE id = OLD.parent_id) IS NOT 'array'
BEGIN
  DELETE FROM lineage WHERE id <> ancestor_id AND id IN (
    WITH RECURSIVE below(id) AS (
      SELECT OLD.parent_id
      UNION SELECT r.parent_id FROM schema_reference r JOIN below b ON r.child_id = b.id
      WHERE r.relation = 'allOf'
        AND NOT EXISTS (SELECT 1 FROM schema p WHERE p.id = r.parent_id AND p.kind = 'array'))
    SELECT id FROM below);
  INSERT OR IGNORE INTO lineage
  SELECT * FROM (
    WITH RECURSIVE below(id) AS (
      SELECT OLD.parent_id
      UNION SELECT r.parent_id FROM schema_reference r JOIN below b ON r.child_id = b.id
      WHERE r.relation = 'allOf'
        AND NOT EXISTS (SELECT 1 FROM schema p WHERE p.id = r.parent_id AND p.kind = 'array')),
    up(id, ancestor_id) AS (
      SELECT id, id FROM below
      UNION SELECT u.id, r.child_id FROM up u
      JOIN schema_reference r ON r.parent_id = u.ancestor_id AND r.relation = 'allOf'
      WHERE NOT EXISTS (SELECT 1 FROM schema p WHERE p.id = r.parent_id AND p.kind = 'array'))
    SELECT id, ancestor_id FROM up
    WHERE id IN (SELECT id FROM schema) AND ancestor_id IN (SELECT id FROM schema));
END;
