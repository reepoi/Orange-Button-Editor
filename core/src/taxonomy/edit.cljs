(ns taxonomy.edit
  "Edits (design doc, Editing model). An edit is the JSON form of one Elm Edit value, tagged
  by constructor:

    {tag: 'CreateSchema', name, kind, references: [{relation, child}]}
    {tag: 'RenameSchema', id, name}            {tag: 'DeleteSchema', id}
    {tag: 'SetDescription', id, text}          {tag: 'SetUsageTips', id, text}
    {tag: 'SetDeprecated', id, deprecated}
    {tag: 'AddReference', parent, relation, child}
    {tag: 'RemoveReference', parent, relation, child}
    {tag: 'SetRelation', parent, from, to}     every reference from, made a to reference
    {tag: 'UpsertItemTypeProperty', id, property: {prop, json_type, is_array, format,
                                                   pattern, unique_items, required}}
    {tag: 'RemoveItemTypeProperty', id, prop}  with its enumeration constants, and the
                                               constraints on it when nothing it composes has it
    {tag: 'UpsertEnumConst', id, constant: {field, const, title, description}}
    {tag: 'RemoveEnumConst', id, field, const}
    {tag: 'UpsertEnumConstProp', id, field, const, constraint: {prop, format, pattern}}
    {tag: 'RemoveEnumConstProp', id, field, const, prop}

  Ids are schema ids, or schema names, which are resolved when the edit runs (a diff names
  schemas, since those it creates have no id yet). const is a JSON value. {tag: 'Compound',
  edits: [...]} is several edits as one: a new item type with its first primitive, a diff, or
  the inverse of an edit that removes more than one row. One form appears only in edit_log: a
  CreateSchema carrying the id it was given (and, in the inverse of a delete, the deleted
  schema's text).

  Each edit runs as fixed parameterised SQL in one transaction. Before it commits, the hard
  checks run over the schemas it touched; a hit rolls it back."
  (:require [taxonomy.db :as db]
            [taxonomy.checks :as checks]))

(defn- fail! [message] (throw (js/Error. message)))

(defn- flag
  "0 or 1 for a column flag sent as a boolean or as a number"
  [v]
  (if (or (= true v) (= 1 v)) 1 0))

(defn- valid-pattern!
  "Fails unless pattern is nil or a regular expression the checks can run (JavaScript, u flag)"
  [pattern]
  (when (some? pattern)
    (try (js/RegExp. pattern "u")
         (catch :default err
           (fail! (str "the pattern " pattern " is not a valid regular expression: " (.-message err)))))))

(defn- one [conn query bind] (first (db/rows conn query bind)))

(defn- const-text
  "A const as the JSON text SQLite stores, so the same value always has the same key"
  [conn value]
  (.selectValue conn "SELECT json(?)" #js [(js/JSON.stringify value)]))

(defn- schema-row [conn id]
  (or (one conn "SELECT * FROM schema WHERE id = ?" [id])
      (fail! (str "no schema with id " id))))

;; Reading the rows an edit is about to change, to build its inverse

(defn- property-of [conn id prop]
  (when-let [p (one conn "SELECT * FROM item_type_property WHERE item_type_id = ? AND prop = ?" [id prop])]
    {:prop (:prop p) :json_type (:json_type p) :is_array (:is_array p) :format (:format p)
     :pattern (:pattern p) :unique_items (:unique_items p) :required (:required p)}))

(defn- enum-consts-of [conn where bind]
  (vec (for [o (db/rows conn (str "SELECT * FROM enum_const WHERE " where " ORDER BY field, const") bind)]
         {:tag "UpsertEnumConst" :id (:schema_id o)
          :constant {:field (:field o) :const (js/JSON.parse (:const o))
                   :title (:title o) :description (:description o)}})))

(defn- enum-const-props-of [conn where bind]
  (vec (for [q (db/rows conn (str "SELECT * FROM enum_const_prop WHERE " where
                                  " ORDER BY field, const, prop") bind)]
         {:tag "UpsertEnumConstProp" :id (:schema_id q) :field (:field q)
          :const (js/JSON.parse (:const q))
          :constraint {:prop (:prop q) :format (:format q) :pattern (:pattern q)}})))

(defn- compound [edits]
  (if (= 1 (count edits)) (first edits) {:tag "Compound" :edits (vec edits)}))

(defn- delete-inverse
  "Everything needed to bring a schema back: itself with its own references, the references
  to it, and its properties, enumeration constants and their constraints"
  [conn id]
  (let [s (schema-row conn id)
        own (db/rows conn "SELECT r.relation, r.child_id FROM schema_reference r
                           WHERE r.parent_id = ? ORDER BY r.relation, r.child_id" [id])
        incoming (db/rows conn "SELECT parent_id, relation FROM schema_reference
                                WHERE child_id = ? AND parent_id <> ? ORDER BY parent_id, relation"
                          [id id])]
    (compound
     (concat
      [{:tag "CreateSchema" :id id :name (:name s) :kind (:kind s)
        :description (:description s) :usage_tips (:usage_tips s) :deprecated (= 1 (:deprecated s))
        :references (mapv (fn [r] {:relation (:relation r) :child (:child_id r)}) own)}]
      (for [r incoming]
        {:tag "AddReference" :parent (:parent_id r) :relation (:relation r) :child id})
      (for [p (db/rows conn "SELECT prop FROM item_type_property WHERE item_type_id = ? ORDER BY prop" [id])]
        {:tag "UpsertItemTypeProperty" :id id :property (property-of conn id (:prop p))})
      (enum-consts-of conn "schema_id = ?" [id])
      (enum-const-props-of conn "schema_id = ?" [id])))))

;; Applying one edit: returns [inverse logged-edit touched-ids]

(declare apply-edit!)

(defn- create! [conn e]
  (let [id (:id e)]
    (db/run! conn "INSERT INTO schema (id, name, kind, description, usage_tips, deprecated)
                   VALUES (?, ?, ?, ?, ?, ?)"
             [id (:name e) (:kind e) (or (:description e) "") (or (:usage_tips e) "")
              (if (:deprecated e) 1 0)])
    (let [id (or id (.selectValue conn "SELECT last_insert_rowid()"))]
      (doseq [r (:references e)]
        (db/run! conn "INSERT INTO schema_reference (parent_id, child_id, relation) VALUES (?, ?, ?)"
                 [id (:child r) (:relation r)]))
      [{:tag "DeleteSchema" :id id} (assoc e :id id) [id]])))

(defn- set-text! [conn e column]
  (let [old (aget (schema-row conn (:id e)) column)]
    (db/run! conn (str "UPDATE schema SET " column " = ? WHERE id = ?") [(:text e) (:id e)])
    [(assoc e :text old) e [(:id e)]]))

(defn- set-deprecated! [conn e]
  (let [old (= 1 (:deprecated (schema-row conn (:id e))))]
    (db/run! conn "UPDATE schema SET deprecated = ? WHERE id = ?" [(if (:deprecated e) 1 0) (:id e)])
    [(assoc e :deprecated old) e [(:id e)]]))

(defn- reference! [conn e add?]
  (let [bind [(:parent e) (:relation e) (:child e)]
        exists? (some? (one conn "SELECT 1 AS x FROM schema_reference
                                  WHERE parent_id = ? AND relation = ? AND child_id = ?" bind))]
    (cond
      (and add? exists?) (fail! "that reference already exists")
      (and (not add?) (not exists?)) (fail! "there is no such reference"))
    (if add?
      (db/run! conn "INSERT INTO schema_reference (parent_id, relation, child_id) VALUES (?, ?, ?)" bind)
      (db/run! conn "DELETE FROM schema_reference WHERE parent_id = ? AND relation = ? AND child_id = ?" bind))
    [(assoc e :tag (if add? "RemoveReference" "AddReference")) e [(:parent e) (:child e)]]))

(defn- set-relation!
  "Moves all of a schema's references of one relation to another: an array's items from all
  of to one of or any of, an object's variants from oneOf to anyOf. Done as one edit, since
  each step alone would break the rules. The parent may have none of the new relation yet,
  so the inverse moves back exactly these."
  [conn e]
  (let [count-of (fn [relation]
                   (.selectValue conn "SELECT count(*) FROM schema_reference WHERE parent_id = ? AND relation = ?"
                                 #js [(:parent e) relation]))]
    (cond
      (= (:from e) (:to e)) (fail! "the relation is already that")
      (zero? (count-of (:from e))) (fail! (str "there are no " (:from e) " references to change"))
      (pos? (count-of (:to e))) (fail! (str "there are " (:to e) " references already")))
    ;; removed and added again, so the triggers check the kinds and keep the lineage
    (let [children (vec (.selectValues conn "SELECT child_id FROM schema_reference
                                             WHERE parent_id = ? AND relation = ?" #js [(:parent e) (:from e)]))]
      (db/run! conn "DELETE FROM schema_reference WHERE parent_id = ? AND relation = ?" [(:parent e) (:from e)])
      (doseq [c children]
        (db/run! conn "INSERT INTO schema_reference (parent_id, relation, child_id) VALUES (?, ?, ?)"
                 [(:parent e) (:to e) c])))
    [(assoc e :from (:to e) :to (:from e)) e [(:parent e)]]))

(defn- upsert-property! [conn e]
  (let [id (:id e)
        p (:property e)
        old (property-of conn id (:prop p))]
    (valid-pattern! (:pattern p))
    (db/run! conn "INSERT INTO item_type_property
                     (item_type_id, prop, json_type, is_array, format, pattern, unique_items, required)
                   VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                   ON CONFLICT (item_type_id, prop) DO UPDATE SET
                     json_type = excluded.json_type, is_array = excluded.is_array,
                     format = excluded.format, pattern = excluded.pattern,
                     unique_items = excluded.unique_items, required = excluded.required"
             [id (:prop p) (:json_type p) (flag (:is_array p)) (:format p) (:pattern p)
              (flag (:unique_items p)) (flag (:required p))])
    [(if old
       {:tag "UpsertItemTypeProperty" :id id :property old}
       {:tag "RemoveItemTypeProperty" :id id :prop (:prop p)})
     e [id]]))

(defn- remove-property!
  "Removes a primitive with what is said of it: its enumeration constants with their
  constraints, and the constraints other constants put on it. Those stay when an item type it
  composes still declares the primitive, since they then constrain that one."
  [conn e]
  (let [id (:id e)
        prop (:prop e)
        old (or (property-of conn id prop) (fail! (str "there is no " prop " to remove")))
        _ (db/run! conn "DELETE FROM item_type_property WHERE item_type_id = ? AND prop = ?" [id prop])
        inherited? (some? (one conn "SELECT 1 AS x FROM lineage l
                                     JOIN item_type_property p ON p.item_type_id = l.ancestor_id
                                     WHERE l.id = ? AND p.prop = ?" [id prop]))
        gone (str "schema_id = ? AND (field = ?" (when-not inherited? " OR prop = ?") ")")
        bind (if inherited? [id prop] [id prop prop])
        enum-consts (enum-consts-of conn "schema_id = ? AND field = ?" [id prop])
        constraints (enum-const-props-of conn gone bind)]
    (db/run! conn (str "DELETE FROM enum_const_prop WHERE " gone) bind)
    (db/run! conn "DELETE FROM enum_const WHERE schema_id = ? AND field = ?" [id prop])
    [(compound (concat [{:tag "UpsertItemTypeProperty" :id id :property old}] enum-consts constraints))
     e [id]]))

(defn- upsert-enum-const! [conn e]
  (let [id (:id e)
        o (:constant e)
        c (const-text conn (:const o))
        old (first (enum-consts-of conn "schema_id = ? AND field = ? AND const = ?" [id (:field o) c]))]
    (db/run! conn "INSERT INTO enum_const (schema_id, field, const, title, description)
                   VALUES (?, ?, ?, ?, ?)
                   ON CONFLICT (schema_id, field, const) DO UPDATE SET
                     title = excluded.title, description = excluded.description"
             [id (:field o) c (or (:title o) "") (or (:description o) "")])
    [(or old {:tag "RemoveEnumConst" :id id :field (:field o) :const (:const o)}) e [id]]))

(defn- remove-enum-const! [conn e]
  (let [id (:id e)
        c (const-text conn (:const e))
        bind [id (:field e) c]
        old (or (first (enum-consts-of conn "schema_id = ? AND field = ? AND const = ?" bind))
                (fail! "there is no such enumeration constant"))
        props (enum-const-props-of conn "schema_id = ? AND field = ? AND const = ?" bind)]
    (db/run! conn "DELETE FROM enum_const WHERE schema_id = ? AND field = ? AND const = ?" bind)
    [(compound (cons old props)) e [id]]))

(defn- upsert-enum-const-prop! [conn e]
  (let [id (:id e)
        c (const-text conn (:const e))
        q (:constraint e)
        _ (valid-pattern! (:pattern q))
        old (first (enum-const-props-of conn "schema_id = ? AND field = ? AND const = ? AND prop = ?"
                                    [id (:field e) c (:prop q)]))]
    (db/run! conn "INSERT INTO enum_const_prop (schema_id, field, const, prop, format, pattern)
                   VALUES (?, ?, ?, ?, ?, ?)
                   ON CONFLICT (schema_id, field, const, prop) DO UPDATE SET
                     format = excluded.format, pattern = excluded.pattern"
             [id (:field e) c (:prop q) (:format q) (:pattern q)])
    [(or old {:tag "RemoveEnumConstProp" :id id :field (:field e) :const (:const e) :prop (:prop q)})
     e [id]]))

(defn- remove-enum-const-prop! [conn e]
  (let [id (:id e)
        bind [id (:field e) (const-text conn (:const e)) (:prop e)]
        old (or (first (enum-const-props-of conn "schema_id = ? AND field = ? AND const = ? AND prop = ?" bind))
                (fail! "there is no such constraint"))]
    (db/run! conn "DELETE FROM enum_const_prop WHERE schema_id = ? AND field = ? AND const = ? AND prop = ?"
             bind)
    [old e [id]]))

(defn- delete! [conn e]
  (let [id (:id e)
        inverse (delete-inverse conn id)
        ;; schemas that referred to it lose a reference, so their rules are checked again
        parents (mapv #(:parent_id %) (db/rows conn "SELECT DISTINCT parent_id FROM schema_reference
                                                WHERE child_id = ? AND parent_id <> ?" [id id]))]
    (db/run! conn "DELETE FROM schema WHERE id = ?" [id])
    [inverse e parents]))

(defn- rename! [conn e]
  (let [old (:name (schema-row conn (:id e)))]
    (db/run! conn "UPDATE schema SET name = ? WHERE id = ?" [(:name e) (:id e)])
    [(assoc e :name old) e [(:id e)]]))

(defn- compound! [conn e]
  (let [results (mapv #(apply-edit! conn %) (:edits e))]
    [(compound (reverse (map first results)))
     (assoc e :edits (mapv second results))
     (vec (mapcat #(nth % 2) results))]))

(defn- resolve-names
  "The edit with schema names replaced by ids. A diff names schemas, because a schema it
  creates has no id until that edit runs; the log keeps the resolved ids."
  [conn e]
  (let [id-of (fn [v]
                (if (string? v)
                  (or (.selectValue conn "SELECT id FROM schema WHERE name = ?" #js [v])
                      (fail! (str "no schema named " v)))
                  v))
        e (reduce (fn [e k] (if (contains? e k) (assoc e k (id-of (get e k))) e))
                  e (if (= "CreateSchema" (:tag e)) [] [:id :parent :child]))]
    (if (contains? e :references)
      (assoc e :references (mapv #(assoc % :child (id-of (:child %))) (:references e)))
      e)))

(defn- apply-edit!
  "Runs one edit's SQL; returns [inverse edit-as-applied touched-ids]"
  [conn e]
  (let [e (if (= "Compound" (:tag e)) e (resolve-names conn e))]
   (case (:tag e)
    "CreateSchema" (create! conn e)
    "RenameSchema" (rename! conn e)
    "DeleteSchema" (delete! conn e)
    "SetDescription" (set-text! conn e "description")
    "SetUsageTips" (set-text! conn e "usage_tips")
    "SetDeprecated" (set-deprecated! conn e)
    "AddReference" (reference! conn e true)
    "RemoveReference" (reference! conn e false)
    "SetRelation" (set-relation! conn e)
    "UpsertItemTypeProperty" (upsert-property! conn e)
    "RemoveItemTypeProperty" (remove-property! conn e)
    "UpsertEnumConst" (upsert-enum-const! conn e)
    "RemoveEnumConst" (remove-enum-const! conn e)
    "UpsertEnumConstProp" (upsert-enum-const-prop! conn e)
    "RemoveEnumConstProp" (remove-enum-const-prop! conn e)
    "Compound" (compound! conn e)
    (fail! (str "unknown edit " (:tag e))))))

(defn- names-text
  "A, B and C; past three, the first three and how many more"
  [names]
  (let [n (count names)]
    (cond (= n 1) (first names)
          (<= n 3) (str (.join (vec (butlast names)) ", ") " and " (last names))
          :else (str (.join (vec (take 3 names)) ", ") " and " (- n 3) " more"))))

(defn- refusal
  "Why an edit was refused, said of the schema it was made on: each problem as what that schema
  would be. Problems it would cause in schemas that use it follow, each once with three of
  them and how many more, unless the edited schema would have the same problem itself: they
  only inherit it."
  [hard edited]
  (let [own (filterv #(= (:name %) edited) hard)
        own-woulds (set (map :would own))
        others (remove #(contains? own-woulds (:would %)) (remove #(= (:name %) edited) hard))
        by-would (group-by :would others)]
    (str
     (.join (vec (concat
                 (map #(str edited " " %) (distinct (map :would own)))
                 (for [would (distinct (map :would others))
                       :let [names (vec (distinct (map :name (by-would would))))]]
                   (str (names-text names)
                        (when edited
                          (str ", which " (if (= 1 (count names)) "uses " "use ") edited ","))
                        " " would))))
           ". ")
         ".")))

(defn- broken-rules
  "The error that rolls an edit back when it breaks hard rules, with what they found"
  [hard live]
  (js/Object.assign (js/Error. "the edit breaks a rule") #js {:hard hard :live live}))

(defn- run-checked!
  "Applies an edit in a transaction and runs the hard checks over the schemas it touched.
  Returns {:ok true :inverse :edit :warnings} or, with nothing changed, {:ok false :error
  :problems}."
  [conn e after!]
  (try
    (db/transact!
     conn
     (fn []
       (let [[inverse applied touched] (apply-edit! conn e)
             live (filterv #(some? (one conn "SELECT 1 AS x FROM schema WHERE id = ?" [%])) touched)
             problems (checks/run conn live)
             hard (checks/hard problems)]
         (when (seq hard) (throw (broken-rules hard live)))
         (after! inverse applied)
         {:ok true :inverse inverse :edit applied
          :warnings (filterv #(= "soft" (:severity %)) problems)})))
    (catch :default err
      (if-let [hard (.-hard err)]
        ;; rolled back by now, so the schema is called what it was before the edit
        {:ok false
         :error (refusal hard (when-let [id (first (.-live err))]
                                (some-> (one conn "SELECT name FROM schema WHERE id = ?" [id]) .-name)))
         :problems hard}
        {:ok false :error (.-message err) :problems []}))))

(defn- log-row [conn where]
  (when-let [r (one conn (str "SELECT * FROM edit_log WHERE " where) [])]
    (assoc r :edit (js/JSON.parse (:edit r)) :inverse (js/JSON.parse (:inverse r)))))

(defn apply!
  "Applies an edit and records it for undo. A new edit drops the edits that were undone."
  [conn e]
  (run-checked! conn e
                (fn [inverse applied]
                  (.exec conn "DELETE FROM edit_log WHERE undone = 1")
                  (db/run! conn "INSERT INTO edit_log (edit, inverse) VALUES (?, ?)"
                           [(js/JSON.stringify applied) (js/JSON.stringify inverse)]))))

(defn apply-unlogged!
  "Applies an edit that is not the user's own, such as changes others made. Undo does not take
  it back, and a rule it breaks does not refuse it: like a file's, its problems are shown.
  {:ok true}, or {:ok false :error} with nothing changed when it cannot be made at all."
  [conn e]
  (try
    (db/transact! conn #(apply-edit! conn e))
    {:ok true}
    (catch :default err
      {:ok false :error (.-message err)})))

(defn undo!
  "Undoes the last edit not yet undone; nil when there is none"
  [conn]
  (when-let [r (log-row conn "undone = 0 ORDER BY seq DESC LIMIT 1")]
    (run-checked! conn (:inverse r)
                  (fn [_ _] (db/run! conn "UPDATE edit_log SET undone = 1 WHERE seq = ?" [(:seq r)])))))

(defn redo!
  "Applies again the earliest undone edit; nil when there is none"
  [conn]
  (when-let [r (log-row conn "undone = 1 ORDER BY seq LIMIT 1")]
    (run-checked! conn (:edit r)
                  (fn [_ _] (db/run! conn "UPDATE edit_log SET undone = 0 WHERE seq = ?" [(:seq r)])))))
