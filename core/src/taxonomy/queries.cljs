(ns taxonomy.queries
  "What the editor's panels show, each query by name. The app asks with {:tag name} and the
  fields the query reads, so the tables are known only here; the columns selected are the
  rows' form, which the app's decoders read (src/Taxonomy.elm)."
  (:require [taxonomy.db :as db]))

(defn- escape-like [text]
  (.replaceAll text (js/RegExp. "[\\\\%_]" "g") "\\$&"))

(defn- like "A pattern matching text anywhere" [text] (str "%" (escape-like text) "%"))

(defn- like-prefix "A pattern matching what starts with text" [text] (str (escape-like text) "%"))

(def ^:private primitive-order
  "SQL for where a primitive p comes among the others"
  (str "CASE p.prop "
       (.join (vec (map-indexed (fn [i prop] (str "WHEN '" prop "' THEN " i)) db/primitive-props)) " ")
       " END"))

;; Searches: a list of filters, each a clause on `schema s` with its parameters

(def ^:private contained
  "Schemas the named one contains: its own references and those of everything it inherits from,
  since lineage holds every schema as its own ancestor too"
  "SELECT r.child_id FROM schema_reference r JOIN lineage l ON l.ancestor_id = r.parent_id JOIN schema p ON p.id = l.id WHERE p.name = ?")

(defn- clause [f]
  (case (:tag f)
    "Text" ["(s.name LIKE ? ESCAPE '\\' OR s.description LIKE ? ESCAPE '\\')" (like (:text f)) (like (:text f))]
    "Kind" (when (not= "any" (:kind f)) ["s.kind = ?" (:kind f)])
    "In" [(str "s.id IN (" contained ")") (:schema f)]
    "InDeep" ["s.id IN (WITH RECURSIVE d(id) AS (SELECT id FROM schema WHERE name = ? UNION SELECT r.child_id FROM schema_reference r JOIN lineage l ON l.ancestor_id = r.parent_id JOIN d ON l.id = d.id) SELECT id FROM d) AND s.name <> ?"
              (:schema f) (:schema f)]
    "Contains" ["s.id IN (SELECT r.parent_id FROM schema_reference r JOIN schema c ON c.id = r.child_id WHERE c.name = ?)" (:schema f)]
    "ContainsDeep" ["s.id IN (WITH RECURSIVE u(id) AS (SELECT id FROM schema WHERE name = ? UNION SELECT r.parent_id FROM schema_reference r JOIN u ON r.child_id = u.id) SELECT id FROM u) AND s.name <> ?"
                    (:schema f) (:schema f)]
    "Root" ["s.kind IN ('object', 'array') AND NOT EXISTS (SELECT 1 FROM schema_reference r WHERE r.child_id = s.id)"]
    "Unused" ["NOT EXISTS (SELECT 1 FROM schema_reference r WHERE r.child_id = s.id)"]
    "Undescribed" ["s.description = ''"]
    "Deprecated" ["s.deprecated = 1"]
    ;; as JSON text: SQLite binds only text, numbers and blobs
    "Named" ["s.name IN (SELECT value FROM json_each(?))" (js/JSON.stringify (:names f))]
    (throw (js/Error. (str "Unknown filter " (:tag f))))))

(defn- shows-item-types?
  "Item types are hidden unless the search asks for a kind or lists what a schema contains or
  is contained by, so drilling into an element shows its item types"
  [filters]
  (some #(contains? #{"Kind" "In" "InDeep" "Contains" "ContainsDeep"} (:tag %)) filters))

(defn- where
  "[condition & params] of a search, whose filters narrow with AND"
  [filters]
  (let [clauses (vec (concat (keep clause filters)
                             (when-not (shows-item-types? filters) [["s.kind <> 'item_type'"]])))]
    (into [(if (seq clauses) (.join (mapv first clauses) " AND ") "1")]
          (mapcat rest clauses))))

(def queries
  "name -> the query's fields to [sql & params]"
  {;; a page of the list, by keyset: limit rows after the last name loaded, "" for the first
   "ListPage"
   (fn [{:keys [filters after limit]}]
     (let [[condition & params] (where filters)]
       (into [(str "SELECT s.name, s.kind, s.description, s.deprecated FROM schema s WHERE (" condition
                   ") AND s.name > ? ORDER BY s.name LIMIT ?")]
             (concat params [after limit]))))

   "ListCount"
   (fn [{:keys [filters]}]
     (let [[condition & params] (where filters)]
       (into [(str "SELECT count(*) AS n FROM schema s WHERE " condition)] params)))

   ;; an object's members, its own and those it inherits, or an array's items, as rows of the
   ;; list: elements, then objects, then arrays, each by name
   "Members"
   (fn [{:keys [schema]}]
     ["SELECT DISTINCT c.name, c.kind, c.description, c.deprecated,
  CASE c.kind WHEN 'element' THEN 0 WHEN 'object' THEN 1 WHEN 'array' THEN 2 ELSE 3 END AS kind_order
FROM schema s
JOIN lineage l ON l.id = s.id
JOIN schema_reference r ON r.parent_id = l.ancestor_id
JOIN schema c ON c.id = r.child_id
WHERE s.name = ?
  AND ((s.kind = 'object' AND r.relation = 'properties') OR (s.kind = 'array' AND l.ancestor_id = s.id))
ORDER BY kind_order, c.name" schema])

   ;; a page of the schemas a schema of parentKind may refer to through the relation, itself
   ;; left out, whose names contain the text: those starting with it first (later 0), then the
   ;; rest (later 1). It starts after the later and name the last page ended with, -1 and ""
   ;; for the first
   "Suggestions"
   (fn [{:keys [parentKind relation schema text later after limit]}]
     ["SELECT s.name, s.kind, (s.name NOT LIKE ? ESCAPE '\\') AS later FROM schema s
JOIN allowed_reference a ON a.child_kind = s.kind AND a.parent_kind = ? AND a.relation = ?
WHERE s.name LIKE ? ESCAPE '\\' AND s.name <> ?
  AND ((s.name NOT LIKE ? ESCAPE '\\'), s.name) > (?, ?)
ORDER BY later, s.name
LIMIT ?" (like-prefix text) parentKind relation (like text) schema (like-prefix text) later after limit])

   ;; names for the search box's completions, those starting with the text first
   "Names"
   (fn [{:keys [text limit]}]
     ["SELECT s.name, s.kind FROM schema s
WHERE s.name LIKE ? ESCAPE '\\'
ORDER BY s.name NOT LIKE ? ESCAPE '\\', s.name
LIMIT ?" (like text) (like-prefix text) limit])

   ;; every schema's kind and whether it is deprecated, which the overview counts
   "Overview"
   (fn [_] ["SELECT name, kind, deprecated FROM schema"])

   "Header"
   (fn [{:keys [schema]}]
     ["SELECT name, kind, description, usage_tips, deprecated FROM schema WHERE name = ?" schema])

   ;; what a schema refers to, itself or through what it inherits (via), with what a document
   ;; holds there. An element's enumeration constant counts are those of the narrowest set in
   ;; its lineage, the one with the fewest, since descendants only narrow
   "References"
   (fn [{:keys [schema]}]
     ["SELECT r.relation, c.name, c.kind, c.description, p.name AS via,
  CASE WHEN c.kind = 'element' THEN
    (SELECT CASE WHEN ip.is_array THEN 'array of ' ELSE '' END || COALESCE(ip.format, ip.json_type)
     FROM lineage l2 JOIN item_type_property ip ON ip.item_type_id = l2.ancestor_id
     WHERE l2.id = c.id AND ip.prop = 'Value'
     ORDER BY ip.format IS NULL, ip.is_array DESC LIMIT 1)
  END AS value_type,
  CASE WHEN c.kind = 'element' THEN
    (SELECT count(*) FROM lineage l2 JOIN enum_const o ON o.schema_id = l2.ancestor_id
     WHERE l2.id = c.id AND o.field = 'Value' GROUP BY o.schema_id ORDER BY count(*) LIMIT 1)
  END AS value_enum_consts,
  CASE WHEN c.kind = 'element' THEN
    (SELECT count(*) FROM lineage l2 JOIN enum_const o ON o.schema_id = l2.ancestor_id
     WHERE l2.id = c.id AND o.field = 'Unit' GROUP BY o.schema_id ORDER BY count(*) LIMIT 1)
  END AS unit_enum_consts,
  CASE WHEN c.kind = 'array' THEN
    (SELECT group_concat(x.name, ', ' ORDER BY x.name) FROM schema_reference r2 JOIN schema x ON x.id = r2.child_id
     WHERE r2.parent_id = c.id)
  END AS array_items,
  CASE WHEN c.kind = 'array' THEN
    (SELECT r2.relation FROM schema_reference r2 WHERE r2.parent_id = c.id LIMIT 1)
  END AS array_relation
FROM lineage l
JOIN schema p ON p.id = l.ancestor_id
JOIN schema_reference r ON r.parent_id = p.id
JOIN schema c ON c.id = r.child_id
WHERE l.id = (SELECT id FROM schema WHERE name = ?)
ORDER BY r.relation, c.name" schema])

   ;; the primitives declared over the lineage, by each item type (source) that declares them
   "Primitives"
   (fn [{:keys [schema]}]
     [(str "SELECT a.name AS source, p.prop, p.json_type, p.is_array, p.format, p.pattern, p.required, p.unique_items
FROM lineage l
JOIN schema a ON a.id = l.ancestor_id
JOIN item_type_property p ON p.item_type_id = a.id
WHERE l.id = (SELECT id FROM schema WHERE name = ?)
ORDER BY " primitive-order ", a.name") schema])

   ;; the enumeration constants over the lineage, each with its constraints as JSON text
   "EnumConsts"
   (fn [{:keys [schema]}]
     ["SELECT a.name AS source, o.field, o.const, o.title, o.description,
  (SELECT json_group_array(json_object('prop', q.prop, 'format', q.format, 'pattern', q.pattern))
   FROM (SELECT * FROM enum_const_prop ORDER BY prop) q
   WHERE q.schema_id = o.schema_id AND q.field = o.field AND q.const = o.const) AS constraints
FROM lineage l
JOIN schema a ON a.id = l.ancestor_id
JOIN enum_const o ON o.schema_id = a.id
WHERE l.id = (SELECT id FROM schema WHERE name = ?)
ORDER BY o.field DESC, o.const" schema])

   ;; the schemas that refer to a schema
   "Users"
   (fn [{:keys [schema]}]
     ["SELECT r.relation, p.name, p.kind FROM schema_reference r JOIN schema p ON p.id = r.parent_id
WHERE r.child_id = (SELECT id FROM schema WHERE name = ?) ORDER BY r.relation, p.name" schema])})

(defn run
  "The rows of a query, as objects"
  [conn query]
  (let [statement (or (get queries (:tag query))
                      (throw (js/Error. (str "Unknown query " (:tag query)))))
        [sql & params] (statement query)]
    (db/rows conn sql (vec params))))
