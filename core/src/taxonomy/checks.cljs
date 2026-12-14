(ns taxonomy.checks
  "The rules that span rows (sql/checks.sql), run over a scope of schemas."
  (:require ["./sql_files.mjs" :as sql]
            [taxonomy.db :as db]))

(def checks
  "[{:rule :severity :query}] parsed from sql/checks.sql"
  (vec (for [part (rest (.split (.-checks_sql sql) #"(?m)^-- check: "))
             :let [[header & body] (.split part "\n")
                   [rule severity] (.split header " ")]]
         {:rule rule :severity severity :query (.join (vec body) "\n")})))

(defn- prepare-scope! [conn ids]
  (.exec conn "CREATE TEMP TABLE IF NOT EXISTS check_scope (id INTEGER PRIMARY KEY)")
  (.exec conn (str "CREATE TEMP VIEW IF NOT EXISTS affected AS "
                   "SELECT DISTINCT l.id FROM lineage l "
                   "JOIN temp.check_scope k ON k.id = l.ancestor_id"))
  (.exec conn "DELETE FROM temp.check_scope")
  (if (nil? ids)
    (.exec conn "INSERT INTO temp.check_scope SELECT id FROM schema")
    (doseq [id ids]
      (db/run! conn "INSERT OR IGNORE INTO temp.check_scope VALUES (?)" [id]))))

(defn run
  "Problems [{:rule :severity :name :detail :would}] among the schemas with the given ids and
  those below them in lineage; every schema when ids is nil. :would, for a hard problem, is why
  an edit that leads to it is refused."
  [conn ids]
  (prepare-scope! conn ids)
  (vec (for [{:keys [rule severity query]} checks
             [name detail would] (.selectArrays conn query)]
         {:rule rule :severity severity :name name :detail detail :would (or would detail)})))

(defn hard [problems] (filterv #(= "hard" (:severity %)) problems))
