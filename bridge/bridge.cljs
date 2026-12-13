(ns bridge
  "The bridge between the Elm app and the taxonomy core (design doc, Architecture, Port
  protocol). Elm sends requests on one port and gets responses on another; each carries the
  request's id, and each request about a workspace names its database in db."
  (:require ["../core/out/taxonomy/import.mjs" :as import]
            ["../core/out/taxonomy/export.mjs" :as export]
            ["../core/out/taxonomy/edit.mjs" :as edit]
            ["../core/out/taxonomy/example.mjs" :as example]
            ["../core/out/taxonomy/model.mjs" :as model]
            ["../core/out/taxonomy/resolve.mjs" :as resolve]
            ["../core/out/taxonomy/checks.mjs" :as checks]
            ["../core/out/taxonomy/diff.mjs" :as diff]
            ["../core/out/taxonomy/changelog.mjs" :as changelog]
            [github :as github]
            ["../Master-OB-OpenAPI.yaml?url$default" :as bundled-url]))

(def ^:private workspaces
  "db name -> {:conn :text :base :model :github}: the workspace's database, the text it was
  opened from, that text imported again as the base its changes are measured against (made on
  first use), the taxonomy read into maps for examples and resolved definitions, kept until
  the next edit, and for a GitHub source the repository and commit it came from"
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

(defn- taxonomy-model [w]
  (or (:model w)
      (let [m (model/model (:conn w))]
        (aset w "model" m)
        m)))

(defn ^:async source-text
  "{:text} for a source, and for a GitHub one :github {:repo :sha :path} too"
  [source]
  (case (.-kind source)
    "text" {:text (.-text source)}
    "bundled" {:text (js-await (.text (js-await (js/fetch bundled-url))))}
    "github" (let [{:keys [text sha path]} (js-await (github/open-text (.-owner source) (.-repo source) (.-ref source)))]
               {:text text :github {:repo (str (.-owner source) "/" (.-repo source)) :sha sha :path path}})))

(defn- pull-request-body
  "The pull request's description: the change log, as the Changes view shows it"
  [log]
  (str "## Changes\n\n"
       (if (seq log) (.join (.map log #(str "- " %)) "\n") "No changes to the schemas.")
       "\n\n---\nSaved from the Orange Button Taxonomy Editor.\n"))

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

(defn ^:async base-of
  "The workspace's source as a database, to diff against; imported once"
  [w]
  (or (:base w)
      (let [b (:db (js-await (import/import-yaml (:text w))))]
        (aset w "base" b)
        b)))

(defn- changed-names
  "The schemas the edits change, by their names after the edits"
  [edits]
  (vec (sort (distinct (keep (fn [e]
                               (case (:tag e)
                                 ("CreateSchema" "RenameSchema") (:name e)
                                 "DeleteSchema" nil
                                 ("AddReference" "RemoveReference") (:parent e)
                                 (:id e)))
                             edits)))))

(defn- kind-in
  "A schema's kind by name, looked up in each database in turn"
  [conns]
  (fn [n] (some #(.selectValue % "SELECT kind FROM schema WHERE name = ?" #js [n]) conns)))

(defn ^:async changes
  "The workspace's changes since it was opened: the edits that turn its source into it, what
  each depends on, the change log, and the names of the schemas changed"
  [w]
  (let [base (js-await (base-of w))
        edits (diff/diff base (:conn w))]
    {:edits edits
     :dependencies (mapv #(vec (sort %)) (diff/dependencies edits))
     :log (changelog/change-log edits (kind-in [(:conn w) base]))
     :changed (changed-names edits)}))

(defn ^:async revert!
  "Takes back the changes at the given indexes, and every change that depends on them, as
  one edit, which undo can bring back. The goal is the source with the other changes; the
  edits that turn the workspace into it are applied together."
  [w indexes expected]
  (let [base (js-await (base-of w))
        edits (diff/diff base (:conn w))]
    (if (not= expected (count edits))
      {:ok false :error "The changes have changed since they were listed; look at them again." :problems []}
      (let [goal (:db (js-await (import/import-yaml (:text w))))]
        (try
          (let [kept (:kept (diff/drop-edits edits indexes))
                built (diff/apply-diff! goal kept)]
            (if-not (:ok built)
              {:ok false :error (str "The other changes do not stand without these: " (:error built)) :problems []}
              (diff/apply-diff! (:conn w) (diff/diff (:conn w) goal))))
          (finally (.close goal)))))))

(defn- download! [text filename type]
  (let [url (js/URL.createObjectURL (js/Blob. #js [text] #js {:type type}))
        a (js/document.createElement "a")]
    (set! (.-href a) url)
    (set! (.-download a) filename)
    (.click a)
    (js/setTimeout #(js/URL.revokeObjectURL url) 1000)))

(defn- changed!
  "After an edit, undo or redo: the taxonomy model no longer matches"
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
        "Open" (let [{:keys [text github]} (js-await (source-text (.-source req)))
                     result (try (js-await (import/import-yaml text))
                                 (catch :default e
                                   (throw (if (and github (.endsWith (:path github) ".json"))
                                            (js/Error. (str (:repo github) " holds only " (:path github)
                                                            ", which is not in the form the editor reads (" (.-message e)
                                                            "). Open the bundled file and save it to GitHub to add "
                                                            github/taxonomy-file " beside it."))
                                            e))))]
                 (when-let [old (.get workspaces db)]
                   (.close (:conn old))
                   (some-> (:base old) .close))
                 (.set workspaces db {:conn (:db result) :text text :base nil :model nil :github github})
                 {:tag "Opened" :id id :problems (:problems result)
                  :commit (:sha github) :path (:path github)})
        "SignIn" (let [user (js-await (github/sign-in! (.-token req)))]
                   (assoc user :tag "SignedIn" :id id))
        "SignOut" (do (github/sign-out!) {:tag "SignedOut" :id id})
        "Forks" {:tag "Forks" :id id :forks (js-await (github/forks))}
        "Refs" (assoc (js-await (github/refs (.-owner req) (.-repo req))) :tag "Refs" :id id)
        "Save" (let [w (workspace db)
                     {:keys [log]} (js-await (changes w))
                     r (js-await (github/save! {:text (export/export-yaml (:conn w) "sugared")
                                                :branch (.trim (.-branch req))
                                                :title (.trim (.-title req))
                                                :body (pull-request-body log)
                                                :from (:github w)}))]
                 (assoc r :tag "Saved" :id id))
        "Close" (do (when-let [w (.get workspaces db)]
                      (.close (:conn w))
                      (some-> (:base w) .close))
                    (.delete workspaces db)
                    {:tag "Closed" :id id})
        "Query" {:tag "Rows" :id id
                 :rows (select (:conn (workspace db)) (.-sql req) (or (.-params req) #js []))}
        "Apply" (let [w (workspace db)] (edit-result id (:conn w) (changed! w (edit/apply! (:conn w) (.-edit req)))))
        "Undo" (let [w (workspace db)] (edit-result id (:conn w) (changed! w (edit/undo! (:conn w)))))
        "Redo" (let [w (workspace db)] (edit-result id (:conn w) (changed! w (edit/redo! (:conn w)))))
        "Changes" (assoc (js-await (changes (workspace db))) :tag "Changes" :id id)
        "Revert" (let [w (workspace db)]
                   (edit-result id (:conn w) (changed! w (js-await (revert! w (.-indexes req) (.-expected req))))))
        "Copy" (do (js-await (.writeText js/navigator.clipboard (.-text req)))
                   {:tag "Delivered" :id id})
        "Export" (let [yaml (export/export-yaml (:conn (workspace db)) (or (.-form req) "sugared"))]
                   (if (= "download" (.-deliver req))
                     (do (download! yaml (or (.-filename req) "Master-OB-OpenAPI.yaml") "application/yaml")
                         {:tag "Delivered" :id id})
                     {:tag "Exported" :id id :yaml yaml}))
        ;; depth null is the whole example, which Copy and Download deliver here, since it
        ;; can be a few megabytes
        "Example" (let [r (example/generate-in (taxonomy-model (workspace db)) (.-schema req) (.-seed req) (.-depth req)
                                              (or (.-open req) []))
                        deliver (.-deliver req)]
                    (if deliver
                      (let [text (js/JSON.stringify (:value r) nil 2)]
                        (if (= "copy" deliver)
                          (js-await (.writeText js/navigator.clipboard text))
                          (download! text (str (.-schema req) "-example.json") "application/json"))
                        {:tag "Delivered" :id id})
                      {:tag "Example" :id id :value (:value r) :collapsed (:collapsed r)}))
        ;; the OpenAPI tab's definition
        "Definition" (let [w (workspace db)
                           r (resolve/definition-in (:conn w) (taxonomy-model w) (.-schema req))
                           deliver (.-deliver req)]
                       (if deliver
                         (do (if (= "copy" deliver)
                               (js-await (.writeText js/navigator.clipboard (:yaml r)))
                               (download! (:yaml r) (str (.-schema req) "-openapi.yaml") "application/yaml"))
                             {:tag "Delivered" :id id})
                         {:tag "Definition" :id id :lines (:lines r)}))
        {:tag "Failed" :id id :error (str "Unknown request " (.-tag req)) :problems []})
      (catch :default e
        {:tag "Failed" :id id :error (or (.-message e) (str e)) :problems []}))))
