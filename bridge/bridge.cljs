(ns bridge
  "The bridge between the Elm app and the taxonomy core (design doc, Architecture, Port
  protocol). Elm sends requests on one port and gets responses on another; each carries the
  request's id, and each request about a workspace names its database in db."
  (:require ["../core/out/taxonomy/import.mjs" :as import]
            ["../core/out/taxonomy/export.mjs" :as export]
            ["../core/out/taxonomy/edit.mjs" :as edit]
            ["../core/out/taxonomy/example.mjs" :as example]
            ["../core/out/taxonomy/checks.mjs" :as checks]
            ["../Master-OB-OpenAPI.yaml?url$default" :as bundled-url]))

(def ^:private workspaces
  "db name -> {:conn, :model}, the model being example generation's read of the taxonomy,
  kept until the next edit"
  (js/Map.))

(defn- workspace [db]
  (or (.get workspaces db) (throw (js/Error. (str "No open workspace named " db)))))

(defn- select
  "The rows of one statement as objects. A statement that could change the database is
  refused, so no query can change a workspace except through an edit."
  [conn sql params]
  (let [stmt (.prepare conn sql)]
    (try
      (when-not (.isReadOnly stmt) (throw (js/Error. "Only read-only statements can be queried")))
      (when (pos? (count params)) (.bind stmt params))
      (let [out #js []]
        (while (.step stmt) (.push out (.get stmt #js {})))
        out)
      (finally (.finalize stmt)))))

(defn- example-model [w]
  (or (:model w)
      (let [m (example/model (:conn w))]
        (aset w "model" m)
        m)))

(defn ^:async source-text [source]
  (case (.-kind source)
    "text" (.-text source)
    "bundled" (js-await (.text (js-await (js/fetch bundled-url))))))

(defn- history
  "How many edits can be undone and redone"
  [conn]
  {:undo (.selectValue conn "SELECT count(*) FROM edit_log WHERE undone = 0")
   :redo (.selectValue conn "SELECT count(*) FROM edit_log WHERE undone = 1")})

(defn unsaved?
  "Whether any workspace has edits in effect, for the warning before the page unloads"
  []
  (some (fn [w] (pos? (.selectValue (:conn w) "SELECT count(*) FROM edit_log WHERE undone = 0")))
        (js/Array.from (.values workspaces))))

(defn- friendly
  "SQLite's messages for the few errors people meet often, said plainly"
  [message]
  (cond
    (.includes message "UNIQUE constraint failed: schema.name") "A schema with that name already exists."
    (.includes message "UNIQUE constraint failed") "That is already there."
    :else (.replace message #"^SQLITE_\w+: sqlite3 result code \d+: " "")))

(defn- edit-result
  "The answer to an edit, undo or redo. After a change it carries every problem in the
  workspace, which a full check finds in tens of milliseconds, so the list's markers stay
  current."
  [id conn result]
  (cond (nil? result) {:tag "Nothing" :id id}
        (:ok result) {:tag "Applied" :id id :warnings (:warnings result)
                      :problems (checks/run conn nil) :history (history conn)}
        :else {:tag "Failed" :id id :error (friendly (:error result)) :problems (:problems result)}))

(defn- download! [text filename type]
  (let [url (js/URL.createObjectURL (js/Blob. #js [text] #js {:type type}))
        a (js/document.createElement "a")]
    (set! (.-href a) url)
    (set! (.-download a) filename)
    (.click a)
    (js/setTimeout #(js/URL.revokeObjectURL url) 1000)))

(defn- changed!
  "After an edit, undo or redo: the example model no longer matches"
  [w result]
  (aset w "model" nil)
  result)

(defn ^:async handle
  "The response to one request"
  [req]
  (let [id (.-id req)
        db (.-db req)]
    (try
      (case (.-tag req)
        "Open" (let [text (js-await (source-text (.-source req)))
                     result (js-await (import/import-yaml text))]
                 (when-let [old (.get workspaces db)] (.close (:conn old)))
                 (.set workspaces db {:conn (:db result) :model nil})
                 {:tag "Opened" :id id :problems (:problems result)})
        "Close" (do (when-let [w (.get workspaces db)] (.close (:conn w)))
                    (.delete workspaces db)
                    {:tag "Closed" :id id})
        "Query" {:tag "Rows" :id id
                 :rows (select (:conn (workspace db)) (.-sql req) (or (.-params req) #js []))}
        "Apply" (let [w (workspace db)] (edit-result id (:conn w) (changed! w (edit/apply! (:conn w) (.-edit req)))))
        "Undo" (let [w (workspace db)] (edit-result id (:conn w) (changed! w (edit/undo! (:conn w)))))
        "Redo" (let [w (workspace db)] (edit-result id (:conn w) (changed! w (edit/redo! (:conn w)))))
        "Export" (let [yaml (export/export-yaml (:conn (workspace db)))]
                   (if (= "download" (.-deliver req))
                     (do (download! yaml (or (.-filename req) "Master-OB-OpenAPI.yaml") "application/yaml")
                         {:tag "Delivered" :id id})
                     {:tag "Exported" :id id :yaml yaml}))
        ;; depth null is the whole example, which Copy and Download deliver here, since it
        ;; can be a few megabytes
        "Example" (let [r (example/generate-in (example-model (workspace db)) (.-schema req) (.-seed req) (.-depth req))
                        deliver (.-deliver req)]
                    (if deliver
                      (let [text (js/JSON.stringify (:value r) nil 2)]
                        (if (= "copy" deliver)
                          (js-await (.writeText js/navigator.clipboard text))
                          (download! text (str (.-schema req) "-example.json") "application/json"))
                        {:tag "Delivered" :id id})
                      {:tag "Example" :id id :value (:value r) :collapsed (:collapsed r)}))
        {:tag "Failed" :id id :error (str "Unknown request " (.-tag req)) :problems []})
      (catch :default e
        {:tag "Failed" :id id :error (or (.-message e) (str e)) :problems []}))))
