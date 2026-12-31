(ns taxonomy.import
  "Import: a taxonomy YAML file to rows (design doc, Import). Parsing and desugaring are
  here; the transform itself is sql/import.sql, which reads only the core form (see
  taxonomy.sugar). It reads the keys the editor models, and any other key is dropped."
  (:require ["js-yaml$default" :as yaml]
            ["./sql_files.mjs" :as sql]
            [taxonomy.db :as db]
            [taxonomy.sugar :as sugar]
            [taxonomy.checks :as checks]))

(defn parse
  "The YAML text as plain JSON data. The core schema keeps dates and the like as strings."
  [text]
  (yaml/load text #js {:schema yaml/CORE_SCHEMA}))

(defn- object? [x] (and (some? x) (= "object" (js/typeof x)) (not (array? x))))

(defn- taxonomy!
  "The document, when it is one with schemas, though it may have none yet. Any other file would
  open as an empty taxonomy, and saving it would delete every schema."
  [doc]
  (if (and (object? doc) (object? (.-components doc)) (object? (.. doc -components -schemas)))
    doc
    (throw (js/Error. "The file is not a taxonomy: it has no components.schemas."))))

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
  (.exec conn (str "DROP VIEW temp.part; DROP TABLE temp.raw_reference; DROP TABLE temp.raw_enum_const; "
                   "DROP TABLE temp.raw_schema; DROP TABLE temp.raw_document; "
                   "DROP TABLE temp.import_problem"))
  (.exec conn (.-triggers_sql sql)))

(defn ^:async import-yaml
  "A new database holding the taxonomy in text, and its problems from a full check. Throws
  when the file cannot be imported at all; nothing is kept then."
  [text]
  (let [doc (sugar/desugar (taxonomy! (parse text)))
        conn (js-await (db/open))]
    (try
      (db/transact! conn #(load-rows! conn doc))
      (catch :default e
        (.close conn)
        (throw e)))
    {:db conn :problems (checks/run conn nil)}))
