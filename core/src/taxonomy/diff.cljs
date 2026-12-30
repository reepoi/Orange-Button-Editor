(ns taxonomy.diff
  "Diff (design doc, Diff): the edits that turn one taxonomy into another. Both are imported
  into their own databases and compared row by row, matched by schema name, since ids differ
  between imports. The edits name schemas instead of giving ids, and applying a diff runs its
  edits as one Compound edit, so the checks see only the finished result and one undo takes
  it back."
  (:require [taxonomy.edit :as edit]))

;; Each database as maps keyed by names, so rows can be matched across the two

(defn- rows [conn q] (vec (.selectObjects conn q)))

(defn- by-key [rs key-fn] (into {} (for [r rs] [(key-fn r) r])))

(defn- snapshot [conn]
  {:schemas (by-key (rows conn "SELECT name, kind, description, usage_tips, deprecated FROM schema") #(:name %))
   :refs (by-key (rows conn "SELECT p.name AS parent, r.relation, c.name AS child
                             FROM schema_reference r
                             JOIN schema p ON p.id = r.parent_id JOIN schema c ON c.id = r.child_id")
                 #(str (:parent %) "\u0000" (:relation %) "\u0000" (:child %)))
   :props (by-key (rows conn "SELECT s.name AS schema, p.prop, p.json_type, p.is_array, p.format,
                                     p.pattern, p.unique_items, p.required
                              FROM item_type_property p JOIN schema s ON s.id = p.item_type_id")
                  #(str (:schema %) "\u0000" (:prop %)))
   :enum-consts (by-key (rows conn "SELECT s.name AS schema, o.field, o.const, o.title, o.description
                                FROM enum_const o JOIN schema s ON s.id = o.schema_id")
                    #(str (:schema %) "\u0000" (:field %) "\u0000" (:const %)))
   :enum-const-props (by-key (rows conn "SELECT s.name AS schema, q.field, q.const, q.prop, q.format, q.pattern
                                     FROM enum_const_prop q JOIN schema s ON s.id = q.schema_id")
                         #(str (:schema %) "\u0000" (:field %) "\u0000" (:const %) "\u0000" (:prop %)))})

(defn- rename-in
  "The snapshot with schema names changed by the map, in keys and in rows"
  [snap renames]
  (if (empty? renames)
    snap
    (let [n (fn [name] (get renames name name))
          rekey (fn [m fields key-fn]
                  (into {} (for [[_ r] m
                                 :let [r (reduce (fn [r f] (assoc r f (n (get r f)))) r fields)]]
                             [(key-fn r) r])))]
      {:schemas (rekey (:schemas snap) [:name] #(:name %))
       :refs (rekey (:refs snap) [:parent :child]
                    #(str (:parent %) "\u0000" (:relation %) "\u0000" (:child %)))
       :props (rekey (:props snap) [:schema] #(str (:schema %) "\u0000" (:prop %)))
       :enum-consts (rekey (:enum-consts snap) [:schema]
                       #(str (:schema %) "\u0000" (:field %) "\u0000" (:const %)))
       :enum-const-props (rekey (:enum-const-props snap) [:schema]
                            #(str (:schema %) "\u0000" (:field %) "\u0000" (:const %) "\u0000" (:prop %)))})))

(defn- signature
  "Everything about a schema except its name, for spotting renames: its kind and text, and
  its own rows, with references to itself written as @self"
  [snap name]
  (let [s (get-in snap [:schemas name])
        own (fn [k field] (sort (for [[_ r] (get snap k) :when (= name (get r field))]
                                  (js/JSON.stringify (assoc r field "@self")))))]
    (js/JSON.stringify
     [(:kind s) (:description s) (:usage_tips s) (:deprecated s)
      (sort (for [[_ r] (:refs snap) :when (= name (:parent r))]
              (str (:relation r) " " (if (= name (:child r)) "@self" (:child r)))))
      (own :props :schema) (own :enum-consts :schema) (own :enum-const-props :schema)])))

(defn- find-renames
  "{base-name target-name} for deleted and created schemas that match apart from the name,
  when the match is one to one"
  [base target deleted created]
  (let [sigs (fn [snap names] (group-by #(signature snap %) names))
        d (sigs base deleted)
        c (sigs target created)]
    (into {} (for [[sig olds] d
                   :let [news (get c sig)]
                   :when (and (= 1 (count olds)) (= 1 (count news)))]
               [(first olds) (first news)]))))

;; Edits from rows

(defn- property-edit [p]
  {:tag "UpsertItemTypeProperty" :id (:schema p)
   :property {:prop (:prop p) :json_type (:json_type p) :is_array (= 1 (:is_array p))
              :format (:format p) :pattern (:pattern p)
              :unique_items (= 1 (:unique_items p)) :required (= 1 (:required p))}})

(defn- enum-const-edit [o]
  {:tag "UpsertEnumConst" :id (:schema o)
   :constant {:field (:field o) :const (js/JSON.parse (:const o))
            :title (:title o) :description (:description o)}})

(defn- enum-const-prop-edit [q]
  {:tag "UpsertEnumConstProp" :id (:schema q) :field (:field q) :const (js/JSON.parse (:const q))
   :constraint {:prop (:prop q) :format (:format q) :pattern (:pattern q)}})

(defn- changed
  "[added-or-changed removed] rows of one table, by key"
  [b t]
  [(for [k (sort (keys t)) :when (not= (js/JSON.stringify (get b k)) (js/JSON.stringify (get t k)))]
     (get t k))
   (for [k (sort (keys b)) :when (not (contains? t k))] (get b k))])

(defn diff
  "The edits that turn the base database into the target's taxonomy, in applying order:
  creates and renames, then row changes and added references, then removed references,
  then deletes. Schemas are named, not given by id. With {:renames false}, a rename stays
  a delete and a create (what splitting a rename in the diff view shows)."
  ([base-conn target-conn] (diff base-conn target-conn {:renames true}))
  ([base-conn target-conn options]
  (let [base0 (snapshot base-conn)
        target (snapshot target-conn)
        base-names (set (keys (:schemas base0)))
        target-names (set (keys (:schemas target)))
        ;; a schema whose kind changed is deleted and created again
        rekinded (set (filter #(and (contains? target-names %)
                                    (not= (get-in base0 [:schemas % :kind]) (get-in target [:schemas % :kind])))
                              base-names))
        deleted0 (sort (concat (remove #(contains? target-names %) base-names) rekinded))
        created0 (sort (concat (remove #(contains? base-names %) target-names) rekinded))
        renames (if (false? (:renames options))
                  {}
                  (find-renames base0 target (remove #(contains? rekinded %) deleted0)
                               (remove #(contains? rekinded %) created0)))
        base (rename-in base0 renames)
        deleted (set (remove #(contains? renames %) deleted0))
        created (let [new-names (set (vals renames))]
                  (set (remove #(contains? new-names %) created0)))
        gone? (fn [name] (contains? deleted name))
        ;; rows of deleted schemas compare against nothing, and those of created schemas
        ;; against nothing in the base
        live (fn [m field] (into {} (remove (fn [[_ r]] (gone? (get r field))) m)))
        base-live {:schemas (live (:schemas base) :name)
                   :refs (into {} (remove (fn [[_ r]] (or (gone? (:parent r)) (gone? (:child r)))) (:refs base)))
                   :props (live (:props base) :schema)
                   :enum-consts (live (:enum-consts base) :schema)
                   :enum-const-props (live (:enum-const-props base) :schema)}
        [props+ props-] (changed (:props base-live) (:props target))
        [enum-consts+ enum-consts-] (changed (:enum-consts base-live) (:enum-consts target))
        [enum-const-props+ enum-const-props-] (changed (:enum-const-props base-live) (:enum-const-props target))
        [refs+ refs-] (changed (:refs base-live) (:refs target))
        removed-enum-consts (set (for [o enum-consts-] (str (:schema o) "\u0000" (:field o) "\u0000" (:const o))))]
    (vec
     (concat
      ;; a schema whose kind changed goes first, so its name is free for the create
      (for [n (sort rekinded)] {:tag "DeleteSchema" :id n})
      ;; creates and renames
      (for [n (sort created) :let [s (get-in target [:schemas n])]]
        {:tag "CreateSchema" :name n :kind (:kind s) :references []})
      (for [[old new] (sort-by first renames)]
        {:tag "RenameSchema" :id old :name new})
      ;; row changes and added references
      (for [n (sort (keys (:schemas target)))
            :let [t (get-in target [:schemas n])
                  b (get-in base-live [:schemas n])]
            [column tag] [[:description "SetDescription"] [:usage_tips "SetUsageTips"]]
            :when (not= (get t column) (if b (get b column) ""))]
        {:tag tag :id n :text (get t column)})
      (for [n (sort (keys (:schemas target)))
            :let [t (get-in target [:schemas n])
                  b (get-in base-live [:schemas n])]
            :when (not= (:deprecated t) (if b (:deprecated b) 0))]
        {:tag "SetDeprecated" :id n :deprecated (= 1 (:deprecated t))})
      ;; removing a primitive removes its constants and the constraints nothing else gives it to,
      ;; so what the target inherits is there first, and the removals the target makes are said
      (for [r refs+] {:tag "AddReference" :parent (:parent r) :relation (:relation r) :child (:child r)})
      (map property-edit props+)
      (for [q enum-const-props-
            :when (not (contains? removed-enum-consts (str (:schema q) "\u0000" (:field q) "\u0000" (:const q))))]
        {:tag "RemoveEnumConstProp" :id (:schema q) :field (:field q)
         :const (js/JSON.parse (:const q)) :prop (:prop q)})
      (for [o enum-consts-]
        {:tag "RemoveEnumConst" :id (:schema o) :field (:field o) :const (js/JSON.parse (:const o))})
      (for [p props-] {:tag "RemoveItemTypeProperty" :id (:schema p) :prop (:prop p)})
      (map enum-const-edit enum-consts+)
      (map enum-const-prop-edit enum-const-props+)
      ;; removed references, then deletes
      (for [r refs-] {:tag "RemoveReference" :parent (:parent r) :relation (:relation r) :child (:child r)})
      (for [n (sort deleted) :when (not (contains? rekinded n))] {:tag "DeleteSchema" :id n}))))))

(defn apply-diff!
  "Applies a list of diff edits (all of them, or what is left after the user removed some)
  as one edit"
  [conn edits]
  (if (empty? edits)
    {:ok true :warnings []}
    (edit/apply! conn {:tag "Compound" :edits (vec edits)})))

;; Removing edits from a diff. An edit depends on the edits that make what it names exist:
;; the create or rename that gives a schema its name, the delete that frees a name for a
;; create, the property an enumeration constant enumerates or constrains, and the constant a constraint is
;; on. A property is removed only after the enumeration constants and constraints that use it.

(defn- schemas-named
  "The schema names an edit mentions"
  [e]
  (filterv some? (concat [(:id e) (:parent e) (:child e)]
                         (when (= "CreateSchema" (:tag e)) [(:name e)])
                         (map #(:child %) (:references e)))))

(defn- enum-const-key [e] (str (:id e) "\u0000" (:field e) "\u0000" (js/JSON.stringify (:const e))))

(defn- dependencies
  "For each edit, the indexes of the edits in the list it depends on directly"
  [edits]
  (let [indexed (map-indexed vector edits)
        where (fn [pred] (vec (keep (fn [[i e]] (when (pred e) i)) indexed)))
        tagged (fn [tag pred] (where #(and (= tag (:tag %)) (pred %))))
        property (fn [schema prop]
                   (tagged "UpsertItemTypeProperty" #(and (= schema (:id %)) (= prop (:prop (:property %))))))]
    (vec
     (for [[i e] indexed]
       (set
        (remove #(= i %)
                (concat
                 (for [n (schemas-named e)
                       j (concat (tagged "CreateSchema" #(= n (:name %)))
                                 (tagged "RenameSchema" #(= n (:name %))))]
                   j)
                 (case (:tag e)
                   "CreateSchema" (tagged "DeleteSchema" #(= (:name e) (:id %)))
                   "UpsertEnumConst" (property (:id e) (:field (:constant e)))
                   "UpsertEnumConstProp" (concat (property (:id e) (:field e))
                                                  (property (:id e) (:prop (:constraint e)))
                                                  (tagged "UpsertEnumConst"
                                                          #(= (enum-const-key e)
                                                              (enum-const-key (assoc % :field (:field (:constant %))
                                                                                   :const (:const (:constant %)))))))
                   "RemoveItemTypeProperty" (concat (tagged "RemoveEnumConst"
                                                            #(and (= (:id e) (:id %)) (= (:prop e) (:field %))))
                                                    (tagged "RemoveEnumConstProp"
                                                            #(and (= (:id e) (:id %))
                                                                  (or (= (:prop e) (:field %)) (= (:prop e) (:prop %))))))
                   []))))))))

(defn links
  "What goes with each edit in the list, as indexes in order, the edit's own among them:
  {:needs} the edits it depends on, directly or not, and {:needed-by} the edits that depend on
  it. An edit stands only with all it needs, and is dropped with all it is needed by."
  [edits]
  (let [deps (dependencies edits)
        needs (mapv (fn [i]
                      (loop [found #{i} left [i]]
                        (if (empty? left)
                          (vec (sort found))
                          (let [more (vec (distinct (for [j left d (nth deps j) :when (not (contains? found d))] d)))]
                            (recur (into found more) more)))))
                    (range (count edits)))
        needed-by (mapv (fn [_] #js []) edits)]
    (doseq [[i js] (map-indexed vector needs) j js] (.push (nth needed-by j) i))
    {:needs needs :needed-by needed-by}))

(defn drop-edits
  "{:kept :dropped} after removing the edits at the given indexes and every edit that
  depends on them, directly or not"
  [edits indexes]
  (let [{:keys [needed-by]} (links edits)
        dropped (set (mapcat #(nth needed-by %) indexes))]
    {:kept (vec (keep-indexed (fn [i e] (when-not (contains? dropped i) e)) edits))
     :dropped (vec (keep-indexed (fn [i e] (when (contains? dropped i) e)) edits))}))
