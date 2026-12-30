(ns taxonomy.helpers
  "Shared fixtures and generators for the tests."
  (:require ["node:fs" :as fs]
            ["node:path" :as path]
            ["node:url" :as url]
            ["fast-check$default" :as fc]
            [taxonomy.import :as import]
            [taxonomy.export :as export]))

(def master-path
  (path/resolve (path/dirname (url/fileURLToPath js/import.meta.url)) "../../../Master-OB-OpenAPI.yaml"))

(def master-text (fs/readFileSync master-path "utf8"))

(defn fc-options
  "fast-check settings: a fixed seed in CI, a fresh one when FC_SEED=random, and FC_RUNS cases."
  [runs]
  (let [env (.-env js/process)
        seed (.-FC_SEED env)]
    (cond-> {:numRuns (if (.-FC_RUNS env) (js/Number (.-FC_RUNS env)) runs)}
      (not= "random" seed) (assoc :seed (if seed (js/Number seed) 20261212)))))

(defn ^:async round-trip
  "export(import(text))"
  [text]
  (let [{:keys [db]} (js-await (import/import-yaml text))
        out (export/export-yaml db)]
    (.close db)
    out))

(defn refs-in
  "Every schema name a schema body refers to"
  [body]
  (let [found #js []]
    (letfn [(walk [v]
              (cond (array? v) (doseq [x v] (walk x))
                    (and (some? v) (= "object" (js/typeof v)))
                    (doseq [k (js/Object.keys v)]
                      (if (= "$ref" k)
                        (.push found (.replace (aget v k) "#/components/schemas/" ""))
                        (walk (aget v k))))))]
      (walk body))
    (vec found)))

(defn closure
  "The document holding only the named schemas and everything they refer to, so it is valid."
  [doc names]
  (let [schemas (.. doc -components -schemas)
        keep (js/Set.)]
    (letfn [(add [n] (when-not (.has keep n)
                       (.add keep n)
                       (doseq [r (refs-in (aget schemas n))] (add r))))]
      (doseq [n names] (add n)))
    (let [picked #js {}]
      (doseq [n (js/Object.keys schemas) :when (.has keep n)]
        (aset picked n (aget schemas n)))
      (js/Object.assign #js {} doc #js {:components #js {:schemas picked}}))))

(def sample-doc
  "A valid document from a few schemas of the real taxonomy and their dependencies"
  (let [doc (import/parse master-text)
        names (js/Object.keys (.. doc -components -schemas))]
    (.map (fc/subarray names #js {:minLength 1 :maxLength 4})
          (fn [picked] (closure doc picked)))))

;; Random edits. Each step is an intent with random numbers, turned into a concrete edit
;; against the database as it is at that moment; edits the rules reject are skipped.

(def ^:private kinds ["element" "item_type" "object" "array"])
(def ^:private props ["Value" "Unit" "Decimals" "Precision" "StartTime" "EndTime"])
(def ^:private text (fc/oneof (fc/string #js {:maxLength 12}) (fc/constantFrom "" "a: b" "'q'")))

(def intent
  (fc/record #js {:op (fc/constantFrom "create" "rename" "delete" "describe" "tips" "deprecate" "add-ref"
                                       "remove-ref" "upsert-prop" "remove-prop" "upsert-enum-const"
                                       "remove-enum-const" "upsert-enum-const-prop" "remove-enum-const-prop")
                  :a (fc/nat) :b (fc/nat) :c (fc/nat)
                  :text text
                  :flag (fc/boolean)}))

(defn- pick [rows n] (when (seq rows) (nth rows (mod n (count rows)))))

(defn realize
  "A concrete edit for an intent, or nil when the database offers nothing to apply it to"
  [conn {:keys [op a b c text flag]}]
  (let [ids (fn [where] (vec (.selectValues conn (str "SELECT id FROM schema " where " ORDER BY id"))))
        rows (fn [q] (vec (.selectObjects conn q)))]
    (case op
      "create" (let [kind (pick kinds a)
                     basic (pick (ids "WHERE name IN (SELECT name FROM fixed_item_type WHERE role = 'basic')") b)
                     name (str "New" a "x" b)
                     create {:tag "CreateSchema" :name name :kind kind
                             :references (case kind
                                           "element" [{:relation "allOf" :child basic}]
                                           "item_type" (if-let [t (when flag (pick (ids "WHERE kind = 'item_type'") c))]
                                                         [{:relation "allOf" :child t}] [])
                                           "array" (if-let [e (pick (ids "WHERE kind = 'element'") c)]
                                                     [{:relation "allOf" :child e}] [])
                                           [])}]
                 ;; an item type that composes nothing is created with its first primitive
                 (if (and (= "item_type" kind) (empty? (:references create)))
                   {:tag "Compound"
                    :edits [create {:tag "UpsertItemTypeProperty" :id name
                                    :property {:prop (pick props b) :json_type "string" :is_array false
                                               :required (odd? c)}}]}
                   create))
      "rename" (when-let [id (pick (ids "") a)] {:tag "RenameSchema" :id id :name (str "Renamed" b)})
      "delete" (when-let [id (pick (ids "") a)] {:tag "DeleteSchema" :id id})
      "describe" (when-let [id (pick (ids "") a)] {:tag "SetDescription" :id id :text text})
      "tips" (when-let [id (pick (ids "") a)] {:tag "SetUsageTips" :id id :text text})
      "deprecate" (when-let [id (pick (ids "") a)] {:tag "SetDeprecated" :id id :deprecated flag})
      "add-ref" (when-let [t (pick (rows "SELECT * FROM allowed_reference ORDER BY 1, 2, 3") a)]
                  (let [parent (pick (ids (str "WHERE kind = '" (:parent_kind t) "'")) b)
                        child (pick (ids (str "WHERE kind = '" (:child_kind t) "'")) c)]
                    (when (and parent child)
                      {:tag "AddReference" :parent parent :relation (:relation t) :child child})))
      "remove-ref" (when-let [r (pick (rows "SELECT * FROM schema_reference ORDER BY 1, 2, 3") a)]
                     {:tag "RemoveReference" :parent (:parent_id r) :relation (:relation r)
                      :child (:child_id r)})
      "upsert-prop" (when-let [id (pick (ids "WHERE kind = 'item_type'") a)]
                      {:tag "UpsertItemTypeProperty" :id id
                       :property {:prop (pick props b) :json_type (pick ["string" "number" "integer" "boolean"] c)
                                  :is_array flag :required (odd? c)
                                  :pattern (when (and (zero? (mod c 4)) (even? b)) "^[A-Z]*$")}})
      "remove-prop" (when-let [p (pick (rows "SELECT * FROM item_type_property ORDER BY 1, 2") a)]
                      {:tag "RemoveItemTypeProperty" :id (:item_type_id p) :prop (:prop p)})
      "upsert-enum-const" (when-let [p (pick (rows "SELECT * FROM item_type_property
                                                WHERE prop IN ('Value', 'Unit') ORDER BY 1, 2") a)]
                        {:tag "UpsertEnumConst" :id (:item_type_id p)
                         :constant {:field (:prop p)
                                  :const (case (:json_type p)
                                           "string" (str "C" (mod b 5))
                                           "boolean" flag
                                           (mod b 5))
                                  :title text :description ""}})
      "remove-enum-const" (when-let [o (pick (rows "SELECT * FROM enum_const ORDER BY 1, 2, 3") a)]
                        {:tag "RemoveEnumConst" :id (:schema_id o) :field (:field o)
                         :const (js/JSON.parse (:const o))})
      "upsert-enum-const-prop" (when-let [o (pick (rows "SELECT * FROM enum_const ORDER BY 1, 2, 3") a)]
                             {:tag "UpsertEnumConstProp" :id (:schema_id o) :field (:field o)
                              :const (js/JSON.parse (:const o))
                              :constraint {:prop (if (= "Value" (:field o)) "Unit" "Value")
                                           :pattern (pick ["^[0-9]+$" "^.*$"] b)}})
      "remove-enum-const-prop" (when-let [q (pick (rows "SELECT * FROM enum_const_prop ORDER BY 1, 2, 3, 4") a)]
                             {:tag "RemoveEnumConstProp" :id (:schema_id q) :field (:field q)
                              :const (js/JSON.parse (:const q)) :prop (:prop q)}))))
