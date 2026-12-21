(ns taxonomy.import
  "Import: a taxonomy YAML file to rows (design doc, Import). Parsing, desugaring and the
  sweep for unmodelled keys are here; the transform itself is sql/import.sql, which reads
  only the core form (see taxonomy.sugar)."
  (:require ["js-yaml$default" :as yaml]
            ["./sql_files.mjs" :as sql]
            [taxonomy.db :as db]
            [taxonomy.sugar :as sugar]
            [taxonomy.checks :as checks]))

(defn parse
  "The YAML text as plain JSON data. The core schema keeps dates and the like as strings."
  [text]
  (yaml/load text #js {:schema yaml/CORE_SCHEMA}))

;; The sweep, over the core form. Each kind's known keys as paths, with every name in a
;; properties map written as * and every list position as []. A key whose path is not known
;; goes to unmodelled.

(def ^:private item-type-part
  (let [enum-const ["const" "title" "description"]]
    (concat ["type" "properties" "properties/*" "required" "required/[]"
             "oneOf" "oneOf/[]" "oneOf/[]/properties" "oneOf/[]/properties/*"]
            (for [k ["type" "format" "pattern" "uniqueItems" "items"]] (str "properties/*/" k))
            (for [k ["type" "format" "pattern" "oneOf" "oneOf/[]"]] (str "properties/*/items/" k))
            (for [k enum-const] (str "properties/*/items/oneOf/[]/" k))
            (for [k (concat enum-const ["format" "pattern"])] (str "oneOf/[]/properties/*/" k)))))

(def ^:private ref-list ["allOf" "allOf/[]" "allOf/[]/$ref"])

(def ^:private metadata ["description" "deprecated" "x-ob-usage-tips" "examples"])

(def ^:private known-paths
  {"element" (set (concat metadata ref-list))
   "item_type" (set (concat metadata ref-list
                            item-type-part
                            (map #(str "allOf/[]/" %) item-type-part)))
   "object" (set (concat metadata ref-list
                         ;; variants, beside the allOf
                         (for [r ["oneOf" "anyOf"] s ["" "/[]" "/[]/$ref"]] (str r s))
                         (for [k ["type" "properties" "properties/*" "properties/*/$ref"]]
                           (str "allOf/[]/" k))))
   "array" (set (concat metadata ref-list
                        (for [k (concat ["type" "items"]
                                        (for [r ["allOf" "oneOf" "anyOf"] s ["" "/[]" "/[]/$ref"]]
                                          (str "items/" r s)))]
                          (str "allOf/[]/" k))))})

(def ^:private leaves
  "Keys whose values are read whole, so the sweep does not look inside them"
  #{"description" "deprecated" "x-ob-usage-tips" "examples" "type" "format" "pattern" "uniqueItems"
    "const" "title" "$ref"})

(defn- path-key [k]
  (if (.test #"^[A-Za-z_][A-Za-z0-9_]*$" k) (str "." k) (str "." (js/JSON.stringify k))))

(defn sweep
  "[{:json-path :value}] for the keys of a schema body that the importer does not model."
  [kind body]
  (let [known (get known-paths kind)
        found #js []]
    (letfn [(walk [value norm path]
              (let [names? (.endsWith norm "properties")]  ; a properties map: names are data
                (cond
                  (array? value)
                  (doseq [[i v] (map-indexed vector value)]
                    (visit v (str norm "/[]") (str path "[" i "]")))

                  (and (some? value) (= "object" (js/typeof value)))
                  (doseq [k (js/Object.keys value)]
                    (visit (aget value k) (str norm "/" (if names? "*" k)) (str path (path-key k)))))))
            (visit [v norm path]
              (let [norm (.replace norm #"^/" "")
                    last-key (.at (.split norm "/") -1)]
                (cond
                  (not (contains? known norm)) (.push found {:json-path path :value v})
                  (or (contains? leaves last-key) (.endsWith norm "required/[]")) nil
                  :else (walk v norm path))))]
      (walk body "" "$"))
    (vec found)))

(defn- load-rows! [conn doc]
  (.exec conn (.-staging_sql sql))
  (db/run! conn "INSERT INTO temp.raw_document VALUES (?)" [(js/JSON.stringify doc)])
  (.exec conn (.-import_sql sql))
  (let [problems (db/rows conn "SELECT rule, name, detail FROM temp.import_problem")]
    (when (seq problems)
      ;; the first few name the trouble; a file in another format can have hundreds
      (throw (ex-info (str "The file cannot be imported: "
                           (.join (mapv #(str (:name %) " (" (:rule %) ": " (:detail %) ")") (take 5 problems))
                                  "; ")
                           (when (> (count problems) 5) (str "; and " (- (count problems) 5) " more")))
                      {:problems problems}))))
  (doseq [{:keys [id name kind body]}
          (db/rows conn (str "SELECT s.id, s.name, s.kind, r.body FROM schema s "
                             "JOIN temp.raw_schema r ON r.name = s.name"))
          {:keys [json-path value]} (sweep kind (js/JSON.parse body))]
    (db/run! conn "INSERT INTO unmodelled VALUES (?, ?, ?)"
             [id json-path (js/JSON.stringify value)]))
  (.exec conn (str "DROP VIEW temp.part; DROP TABLE temp.raw_reference; DROP TABLE temp.raw_enum_const; "
                   "DROP TABLE temp.raw_schema; DROP TABLE temp.raw_document; "
                   "DROP TABLE temp.import_problem"))
  (.exec conn (.-triggers_sql sql)))

(defn ^:async import-yaml
  "A new database holding the taxonomy in text, and its problems from a full check. Throws
  when the file cannot be imported at all; nothing is kept then."
  [text]
  (let [doc (sugar/desugar (parse text))
        conn (js-await (db/open))]
    (try
      (db/transact! conn #(load-rows! conn doc))
      (catch :default e
        (.close conn)
        (throw e)))
    {:db conn :problems (checks/run conn nil)}))
