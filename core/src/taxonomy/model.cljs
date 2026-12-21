(ns taxonomy.model
  "The taxonomy as maps, read once, for walks that visit thousands of schemas: example
  generation and the resolved definition. Each lookup says which schema a part comes from,
  so the resolved definition can name it."
  (:require [taxonomy.db :as db]))

(defn- group [rows key-fn]
  (let [m (js/Map.)]
    (doseq [r rows]
      (let [k (key-fn r)]
        (when-not (.has m k) (.set m k #js []))
        (.push (.get m k) r)))
    m))

(defn model
  "The taxonomy as maps, read once; reuse it while the database is unchanged"
  [conn]
  {:schemas (let [m (js/Map.)]
              (doseq [s (db/rows conn "SELECT id, name, kind, description, usage_tips, deprecated FROM schema")]
                (.set m (:name s) s))
              m)
   :refs (group (db/rows conn "SELECT p.name AS parent, r.relation, c.name AS child, c.kind
                               FROM schema_reference r JOIN schema p ON p.id = r.parent_id
                               JOIN schema c ON c.id = r.child_id ORDER BY c.name")
                #(:parent %))
   :lineage (group (db/rows conn "SELECT s.name, a.name AS ancestor FROM lineage l
                                  JOIN schema s ON s.id = l.id JOIN schema a ON a.id = l.ancestor_id
                                  ORDER BY a.name")
                   #(:name %))
   :props (group (db/rows conn "SELECT s.name AS schema, p.* FROM item_type_property p
                                JOIN schema s ON s.id = p.item_type_id ORDER BY p.prop")
                 #(:schema %))
   :enum-consts (group (db/rows conn "SELECT s.name AS schema, o.field, o.const, o.title, o.description
                                  FROM enum_const o JOIN schema s ON s.id = o.schema_id ORDER BY o.const")
                   #(str (:schema %) " " (:field %)))
   :enum-const-props (group (db/rows conn "SELECT s.name AS schema, q.* FROM enum_const_prop q
                                       JOIN schema s ON s.id = q.schema_id ORDER BY q.prop")
                        #(str (:schema %) " " (:field %) " " (:const %)))})

(defn rows-of [m k] (or (.get m k) #js []))

(defn ancestors-of
  "The schema and everything it composes or inherits through allOf, by name"
  [mdl name]
  (mapv #(:ancestor %) (rows-of (:lineage mdl) name)))

(defn variants
  "An object's variants over its lineage: [owner relation [child ...]] for each schema in it
  with oneOf or anyOf references, since what an object inherits from must hold too"
  [mdl name]
  (vec (for [a (ancestors-of mdl name)
             :let [refs (filterv #(contains? #{"oneOf" "anyOf"} (:relation %)) (rows-of (:refs mdl) a))]
             :when (seq refs)]
         [a (:relation (first refs)) (mapv :child refs)])))

(defn primitives
  "The primitives of an element or item type over its lineage: each prop's declaration (one
  per prop, since the rules make the lineage agree, keeping any format or pattern, with
  :sources, the item types that declare it), and the enumeration constants in effect for each enumerated
  field (the narrowest set, i.e. their intersection, with :owner, the item type that has it)"
  [mdl name]
  (let [lineage (ancestors-of mdl name)
        decls (js/Map.)]
    (doseq [a lineage p (rows-of (:props mdl) a)]
      (let [old (.get decls (:prop p))]
        (.set decls (:prop p)
              (if old
                (assoc old :format (or (:format old) (:format p)) :pattern (or (:pattern old) (:pattern p))
                       :required (max (:required old) (:required p))
                       :unique_items (max (:unique_items old) (:unique_items p))
                       :sources (conj (:sources old) a))
                (assoc p :sources [a])))))
    {:decls decls
     :enum-consts (into {} (for [field ["Unit" "Value"]
                             :let [sets (keep (fn [a] (let [os (rows-of (:enum-consts mdl) (str a " " field))]
                                                         (when (seq os) [a os])))
                                              lineage)]
                             :when (seq sets)]
                         [field (let [[owner os] (first (sort-by #(count (second %)) sets))
                                      in-all? (fn [o] (every? (fn [[_ xs]] (some #(= (:const o) (:const %)) xs)) sets))]
                                  {:owner owner
                                   :rows (filterv in-all? os)
                                   :consts (mapv #(:const %) (filterv in-all? os))})]))}))

(defn enum-const-constraints
  "{prop {:format :pattern :from}} that choosing an enumeration constant puts on the other primitives, from
  any item type in the lineage that has the enumeration constant (:from names it)"
  [mdl name field c]
  (into {} (for [a (ancestors-of mdl name)
                 q (rows-of (:enum-const-props mdl) (str a " " field " " c))]
             [(:prop q) {:format (:format q) :pattern (:pattern q) :from a}])))

(defn members
  "An object's members, its own and inherited, by name, as [member from]: from is the schema
  that lists it, the object itself when it is its own"
  [mdl name]
  (let [by-member (js/Map.)]
    (doseq [a (ancestors-of mdl name)
            r (rows-of (:refs mdl) a)
            :when (= "properties" (:relation r))]
      (when (or (not (.has by-member (:child r))) (= a name))
        (.set by-member (:child r) a)))
    (sort-by first (js/Array.from (.entries by-member)))))
