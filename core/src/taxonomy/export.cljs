(ns taxonomy.export
  "Export: rows to the canonical YAML file (design doc, Export). SQL returns the rows in their
  export order; this namespace puts them into each kind's shape in the core form with the
  design guide's key order, taxonomy.sugar makes it compact, and js-yaml writes the text."
  (:require ["js-yaml$default" :as yaml]
            [taxonomy.db :as db]
            [taxonomy.sugar :as sugar]))

(def yaml-options
  "The canonical YAML style. Changing any of these reformats the whole file. Long strings stay
  on one line, so a one-word edit changes one line of a diff instead of rewrapping a paragraph."
  #js {:schema yaml/CORE_SCHEMA
       :noArrayIndent true
       :lineWidth -1
       :quotingType "'"
       :noRefs true})

(defn- group-by-id
  "Rows grouped by a column into a Map of arrays, keeping their order."
  [rows column]
  (let [m (js/Map.)]
    (doseq [row rows]
      (let [k (aget row column)]
        (when-not (.has m k) (.set m k #js []))
        (.push (.get m k) row)))
    m))

(defn- rows-of [m id] (or (.get m id) #js []))

(defn- object
  "A JS object with the given [key value] pairs in order, leaving out nil values."
  [& pairs]
  (let [o #js {}]
    (doseq [[k v] pairs]
      (when (some? v) (aset o k v)))
    o))

(defn- ref [name] (object ["$ref" (str "#/components/schemas/" name)]))

(defn- enum-const-text [o]
  (object ["const" (js/JSON.parse (:const o))] ["title" (:title o)] ["description" (:description o)]))

(defn- property
  "One primitive's declaration; an array's enumeration goes in its items."
  [p enum-consts]
  (let [array? (= 1 (:is_array p))
        restrict [["format" (:format p)] ["pattern" (:pattern p)]]]
    (if array?
      (object ["type" "array"]
              ["items" (apply object ["type" (:json_type p)]
                              (conj restrict
                                    ["oneOf" (when (seq enum-consts) (mapv enum-const-text enum-consts))]))]
              ["uniqueItems" (when (= 1 (:unique_items p)) true)])
      (apply object ["type" (:json_type p)] restrict))))

(defn- item-type-part
  "properties, required and oneOf of an item type, or nil each when it has none"
  [props enum-consts enum-const-props]
  (let [array-fields (set (keep #(when (= 1 (:is_array %)) (:prop %)) props))
        by-field (group-by-id enum-consts "field")
        top-enum-consts (remove #(contains? array-fields (:field %)) enum-consts)
        constraints (js/Map.)]
    (doseq [q enum-const-props]
      (let [k (str (:field q) " " (:const q))]
        (when-not (.has constraints k) (.set constraints k #js []))
        (.push (.get constraints k) q)))
    [["properties" (when (seq props)
                     (apply object (for [p props]
                                     [(:prop p) (property p (rows-of by-field (:prop p)))])))]
     ["required" (let [r (vec (keep #(when (= 1 (:required %)) (:prop %)) props))]
                   (when (seq r) r))]
     ["oneOf" (when (seq top-enum-consts)
                (vec (for [o top-enum-consts
                           :let [own [(:field o) (enum-const-text o)]
                                 others (for [q (rows-of constraints (str (:field o) " " (:const o)))]
                                          [(:prop q) (object ["format" (:format q)]
                                                             ["pattern" (:pattern q)])])]]
                       (object ["properties"
                                (apply object (sort-by first (cons own others)))]))))]]))

(defn- schema-body [s refs props enum-consts enum-const-props]
  (let [desc ["description" (:description s)]
        ;; only when true: a schema that is not deprecated has no deprecated key
        deprecated ["deprecated" (when (= 1 (:deprecated s)) true)]
        tips ["x-ob-usage-tips" (:usage_tips s)]
        refs-named (fn [relation] (for [r refs :when (= relation (:relation r))] (ref (:child r))))]
    (case (:kind s)
      "element"
      (object desc deprecated ["allOf" (vec (refs-named "allOf"))] tips)

      "item_type"
      (let [part (item-type-part props enum-consts enum-const-props)
            composes (vec (refs-named "allOf"))]
        (if (seq composes)
          ;; its own part has no type, which marks it as an item type's part
          (object desc deprecated ["allOf" (conj composes (apply object part))] tips)
          (apply object (concat [desc deprecated ["type" "object"]] part [tips]))))

      "object"
      (object desc deprecated
              ["allOf" (conj (vec (refs-named "allOf"))
                             (object ["type" "object"]
                                     ["properties" (apply object (for [r refs
                                                                       :when (= "properties" (:relation r))]
                                                                   [(:child r) (ref (:child r))]))]))]
              ;; variants, beside the allOf: the value is also one (or any) of these objects
              ["oneOf" (when-let [vs (seq (refs-named "oneOf"))] (vec vs))]
              ["anyOf" (when-let [vs (seq (refs-named "anyOf"))] (vec vs))]
              tips)

      "array"
      ;; one item schema is a one-entry allOf; sugar writes it as items: {$ref}
      (let [relation (:relation (first refs))]
        (object desc deprecated
                ["allOf" [(object ["type" "array"] ["items" (object [relation (vec (refs-named relation))])])]]
                tips)))))

(defn- path-segments
  "The segments of a json_path written by the import sweep, e.g. $.allOf[1].\"x-ob-a\""
  [path]
  (vec (for [[_ name quoted index] (.matchAll path #"\.([A-Za-z_][A-Za-z0-9_]*)|\.(\"(?:[^\"\\]|\\.)*\")|\[(\d+)\]")]
         (cond name name
               quoted (js/JSON.parse quoted)
               :else (js/Number index)))))

(defn- merge-unmodelled!
  "Puts a kept key back at its path, if the place it was in still exists."
  [body path value]
  (let [segments (path-segments path)
        parent (reduce (fn [o k] (when (some? o) (aget o k))) body (butlast segments))]
    (when (and (some? parent) (= "object" (js/typeof parent)))
      (aset parent (last segments) value))))

(defn- reference-query
  "References in export order (see the reference order rules), of every schema or of one"
  [where]
  (str "SELECT r.parent_id, r.relation, c.name AS child
   FROM schema_reference r
   JOIN schema p ON p.id = r.parent_id
   JOIN schema c ON c.id = r.child_id
   LEFT JOIN fixed_item_type f ON f.name = c.name
   " where "
   ORDER BY r.parent_id, r.relation,
     CASE WHEN p.kind <> 'element' THEN 1
          WHEN f.role = 'basic' THEN 0 WHEN f.role = 'time_interval' THEN 2 ELSE 1 END,
     c.name"))

(defn- info-in-order
  "info with its keys in a fixed order: version, title, description, then any others by name"
  [info]
  (when (some? info)
    (let [first-keys ["version" "title" "description"]]
      (apply object (for [k (concat first-keys (sort (remove (set first-keys) (js/Object.keys info))))]
                      [k (aget info k)])))))

(defn document
  "The taxonomy as JSON data in the core form, keys in canonical order."
  [conn]
  (let [refs (group-by-id (db/rows conn (reference-query "")) "parent_id")
        props (group-by-id (db/rows conn "SELECT * FROM item_type_property ORDER BY item_type_id, prop")
                           "item_type_id")
        enum-consts (group-by-id (db/rows conn "SELECT * FROM enum_const ORDER BY schema_id, field, const")
                             "schema_id")
        enum-const-props (group-by-id (db/rows conn "SELECT * FROM enum_const_prop
                                                 ORDER BY schema_id, field, const, prop")
                                  "schema_id")
        unmodelled (group-by-id (db/rows conn "SELECT * FROM unmodelled ORDER BY schema_id, json_path")
                                "schema_id")
        schemas (apply object
                       (for [s (db/rows conn "SELECT * FROM schema ORDER BY name")
                             :let [id (:id s)
                                   body (schema-body s (rows-of refs id) (rows-of props id)
                                                     (rows-of enum-consts id) (rows-of enum-const-props id))]]
                         (do (doseq [u (rows-of unmodelled id)]
                               (merge-unmodelled! body (:json_path u) (js/JSON.parse (:value u))))
                             [(:name s) body])))
        meta (into {} (for [m (db/rows conn "SELECT key, value FROM document_meta ORDER BY key")]
                        [(:key m) (js/JSON.parse (:value m))]))]
    (apply object (concat [["openapi" (get meta "openapi")] ["info" (info-in-order (get meta "info"))]]
                          (for [k (js/Object.keys meta) :when (not (contains? #{"openapi" "info"} k))]
                            [k (get meta k)])
                          [["components" (object ["schemas" schemas])]]))))

(defn schema-json
  "One schema's body in the core form, as the export writes it, or nil when there is none
  of that name"
  [conn name]
  (when-let [s (first (db/rows conn "SELECT * FROM schema WHERE name = ?" [name]))]
    (let [id (:id s)
          of (fn [sql] (db/rows conn sql [id]))
          body (schema-body s
                            (of (reference-query "WHERE r.parent_id = ?"))
                            (of "SELECT * FROM item_type_property WHERE item_type_id = ? ORDER BY prop")
                            (of "SELECT * FROM enum_const WHERE schema_id = ? ORDER BY field, const")
                            (of "SELECT * FROM enum_const_prop WHERE schema_id = ? ORDER BY field, const, prop"))]
      (doseq [u (of "SELECT * FROM unmodelled WHERE schema_id = ? ORDER BY json_path")]
        (merge-unmodelled! body (:json_path u) (js/JSON.parse (:value u))))
      body)))

(defn export-yaml
  "The taxonomy as YAML text: the canonical, sugared form, or the core form when form is
  \"core\"."
  ([conn] (export-yaml conn "sugared"))
  ([conn form]
   (let [doc (document conn)]
     (yaml/dump (if (= "core" form) doc (sugar/sugar doc)) yaml-options))))
