(ns taxonomy.db
  "Opening a workspace database: tables, SQL functions and small query helpers."
  (:require ["@sqlite.org/sqlite-wasm$default" :as init-sqlite]
            ["./sql_files.mjs" :as sql]))

(def ^:private sqlite (init-sqlite))

(def primitive-props
  "The primitives an item type can declare, in the order they are shown. The tables allow
  these (item_type_property in sql/schema.sql), and the app has them too (src/Taxonomy.elm,
  primitiveProps); tests check that the three agree."
  ["Value" "Unit" "Decimals" "Precision" "StartTime" "EndTime"])

(def ^:private regexes (js/Map.))

(defn- regex [pattern]
  (or (.get regexes pattern)
      (let [r (js/RegExp. pattern "u")]
        (.set regexes pattern r)
        r)))

(def ^:private formats
  {"date" #"^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$"
   "date-time" #"^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])[Tt]([01]\d|2[0-3]):[0-5]\d:([0-5]\d|60)(\.\d+)?([Zz]|[+-]([01]\d|2[0-3]):[0-5]\d)$"})

(defn format-ok?
  "Whether value has the JSON Schema format; formats the editor does not know always pass."
  [format value]
  (let [r (get formats format)]
    (or (nil? r) (and (string? value) (.test r value)))))

(defn- add-functions!
  "SQLite has no regular expressions, so the checks call these. Every connection gets them."
  [db]
  (.createFunction db "regexp"
                   (fn [_ pattern value]
                     (if (and (string? pattern) (string? value) (.test (regex pattern) value)) 1 0))
                   #js {:arity 2 :deterministic true})
  (.createFunction db "format_ok"
                   (fn [_ format value] (if (format-ok? format value) 1 0))
                   #js {:arity 2 :deterministic true}))

(defn ^:async open
  "A new in-memory database with the taxonomy tables and SQL functions."
  []
  (let [s (js-await sqlite)
        db (new (.. s -oo1 -DB) ":memory:" "c")]
    (add-functions! db)
    (.exec db (.-schema_sql sql))
    db))

(defn ^:async open-with-triggers
  "A new empty database ready for edits: tables, triggers and SQL functions."
  []
  (let [db (js-await (open))]
    (.exec db (.-triggers_sql sql))
    db))

(defn rows
  "The rows of a query as objects."
  ([db query] (rows db query []))
  ([db query bind] (.selectObjects db query bind)))

(defn run! [db query bind] (.exec db #js {:sql query :bind bind}))

(defn transact!
  "Runs f inside a transaction; any error rolls it back and is rethrown."
  [db f]
  (.exec db "BEGIN")
  (try
    (let [result (f)]
      (.exec db "COMMIT")
      result)
    (catch :default e
      (.exec db "ROLLBACK")
      (throw e))))
