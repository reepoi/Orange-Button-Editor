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
            ["../core/out/taxonomy/replay.mjs" :as replay]
            [github :as github]
            ["../Master-OB-OpenAPI.yaml?url$default" :as bundled-url]))

(def ^:private workspaces
  "db name -> the workspace:
  :conn its database
  :text the text it was opened from or last saved as, and :saved that text imported again
    (made on first use), which tells whether there is anything to save
  :baseText for a pull request, the taxonomy where its branch left the base, and :base that
    imported, which the Changes view measures from; without one it measures from :saved
  :model the taxonomy read into maps for examples and resolved definitions, kept until the
    next edit
  :kind the kind of source it was opened from, as source-text reads it
  :github for a GitHub source the repository, commit and file it came from or was saved as
  :branch {:repo :branch} the branch a save can commit to, :pull {:repo :number :author} its
    pull request
  :unsaved how many changes it holds that are not saved, as last counted; nil after an edit
  :other {:db :conn} what it is compared with, when that is not an open workspace: imported
    once, and kept until it is compared with something else"
  (js/Map.))

(def ^:private opening
  "db name -> the id of the Open request loading it. A request that is no longer the one here
  when its file has loaded was closed, or asked for again, and what it loaded is discarded."
  (js/Map.))

(defn- close-all! [w]
  (.close (:conn w))
  (some-> (:saved w) .close)
  (some-> (:base w) .close)
  (some-> (:other w) :conn .close))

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
  "{:text} for a source, and for a GitHub one :github {:repo :sha :path} and the branch it is
  on (:branch, :default) too; for a pull request also :baseText and :pull, the bar's facts"
  [source]
  (case (.-kind source)
    "text" {:text (.-text source)}
    "bundled" {:text (js-await (.text (js-await (js/fetch bundled-url))))}
    "github" (let [repo (str (.-owner source) "/" (.-repo source))
                   {:keys [text sha path branch default]} (js-await (github/open-text (.-owner source) (.-repo source) (.-ref source)))]
               {:text text :github {:repo repo :sha sha :path path}
                :branch (when branch {:repo repo :branch branch}) :default default})
    "pull" (let [repo (str (.-owner source) "/" (.-repo source))
                 r (js-await (github/open-pull (.-owner source) (.-repo source) (.-number source)))]
             {:text (:text r) :github {:repo repo :sha (:sha r) :path (:path r)}
              :branch (when-let [b (:branch r)] {:repo (:repo b) :branch (:name b)})
              :baseText (:baseText r) :pull (:pull r)})))

(defn- pull-request-body
  "The pull request's description: the change log, as the Changes view shows it, or why there
  is none"
  [log]
  (str "## Changes\n\n"
       (cond (nil? log) "The change log starts with the next pull request: the base holds no taxonomy the editor reads."
             (seq log) (.join (.map log #(str "- " %)) "\n")
             :else "No changes to the schemas.")
       "\n\n---\nOpened from the Orange Button Taxonomy Editor.\n"))

(defn- history
  "How many edits can be undone and redone"
  [conn]
  {:undo (.selectValue conn "SELECT count(*) FROM edit_log WHERE undone = 0")
   :redo (.selectValue conn "SELECT count(*) FROM edit_log WHERE undone = 1")})

(defn unsaved?
  "Whether any workspace has changes not saved, for the warning before the page unloads: as
  last counted, or after an edit whether it has edits in effect"
  []
  (some (fn [w] (if (some? (:unsaved w))
                  (pos? (:unsaved w))
                  (pos? (.selectValue (:conn w) "SELECT count(*) FROM edit_log WHERE undone = 0"))))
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

(defn ^:async saved-of
  "The workspace as last saved or opened, as a database; imported once"
  [w]
  (or (:saved w)
      (let [b (:db (js-await (import/import-yaml (:text w))))]
        (aset w "saved" b)
        b)))

(defn ^:async base-of
  "What the workspace's changes are measured from, as a database: for a pull request where
  its branch left the base, otherwise the workspace as last saved"
  [w]
  (if-not (:baseText w)
    (js-await (saved-of w))
    (or (:base w)
        (let [b (:db (js-await (import/import-yaml (:baseText w))))]
          (aset w "base" b)
          b))))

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
        edits (diff/diff base (:conn w))
        unsaved (if (:baseText w) (count (diff/diff (js-await (saved-of w)) (:conn w))) (count edits))]
    (aset w "unsaved" unsaved)
    {:edits edits
     :dependencies (mapv #(vec (sort %)) (diff/dependencies edits))
     :log (changelog/change-log edits (kind-in [(:conn w) base]))
     :changed (changed-names edits)
     :unsaved unsaved}))

(defn ^:async revert!
  "Takes back the changes at the given indexes, and every change that depends on them, as
  one edit, which undo can bring back. The goal is the source with the other changes; the
  edits that turn the workspace into it are applied together."
  [w indexes expected]
  (let [base (js-await (base-of w))
        edits (diff/diff base (:conn w))]
    (if (not= expected (count edits))
      {:ok false :error "The changes have changed since they were listed; look at them again." :problems []}
      (let [goal (:db (js-await (import/import-yaml (or (:baseText w) (:text w)))))]
        (try
          (let [kept (:kept (diff/drop-edits edits indexes))
                built (diff/apply-diff! goal kept)]
            (if-not (:ok built)
              {:ok false :error (str "The other changes do not stand without these: " (:error built)) :problems []}
              (diff/apply-diff! (:conn w) (diff/diff (:conn w) goal))))
          (finally (.close goal)))))))

(defn ^:async other-of
  "The database a workspace is compared with: the open workspace named other-db, as it is
  now, or else the source read and imported, kept for the next comparison"
  [w other-db source]
  (if-let [o (.get workspaces other-db)]
    (:conn o)
    (if (= other-db (:db (:other w)))
      (:conn (:other w))
      (do
        (when-not source
          (throw (js/Error. "That file is no longer open. Open it again to compare with it.")))
        (let [conn (:db (js-await (import/import-yaml (:text (js-await (source-text source))))))]
          (some-> (:other w) :conn .close)
          (aset w "other" {:db other-db :conn conn})
          conn)))))

(defn ^:async compare
  "The edits that would make the workspace match the other taxonomy, what each depends on,
  and their change log"
  [w other-db source]
  (let [other (js-await (other-of w other-db source))
        edits (diff/diff (:conn w) other)]
    {:edits edits
     :dependencies (mapv #(vec (sort %)) (diff/dependencies edits))
     :log (changelog/change-log edits (kind-in [other (:conn w)]))}))

(defn ^:async bring-in!
  "Applies the comparison's edits but the dropped ones, and those that depend on them, as one
  edit, which undo takes back. Refused when either side changed since the edits were listed."
  [w other-db source dropped expected]
  (let [edits (diff/diff (:conn w) (js-await (other-of w other-db source)))]
    (if (not= expected (count edits))
      {:ok false :error "One side has changed since the edits were listed; look at them again." :problems []}
      (diff/apply-diff! (:conn w) (:kept (diff/drop-edits edits dropped))))))

(defn- download! [text filename type]
  (let [url (js/URL.createObjectURL (js/Blob. #js [text] #js {:type type}))
        a (js/document.createElement "a")]
    (set! (.-href a) url)
    (set! (.-download a) filename)
    (.click a)
    (js/setTimeout #(js/URL.revokeObjectURL url) 1000)))

(defn- changed!
  "After an edit, undo or redo: the taxonomy model no longer matches, and what is unsaved is
  to be counted again"
  [w result]
  (aset w "model" nil)
  (aset w "unsaved" nil)
  result)

(defn- saved!
  "After a save: the exported text is the workspace's saved state, at the new commit. Saved
  to a new branch, a pull request's workspace becomes that branch's: its changes are measured
  from the commit, as any branch's are."
  [w text onto {:keys [repo branch sha]}]
  (some-> (:saved w) .close)
  (aset w "saved" nil)
  (aset w "text" text)
  (aset w "unsaved" 0)
  (aset w "github" {:repo repo :sha sha :path github/taxonomy-file})
  (aset w "branch" {:repo repo :branch branch})
  (when-not onto
    (some-> (:base w) .close)
    (aset w "base" nil)
    (aset w "baseText" nil)
    (aset w "pull" nil)))

(defn ^:async start-text
  "What the workspace's changes are replayed from when they are saved on the taxonomy
  repository's main branch: the bundled file as it was built in, or for a branch of another
  repository the taxonomy at the commit it left main at. nil for a file from disk, whose
  past nobody knows."
  [w main]
  (cond
    (:github w)
    (let [{:keys [repo sha]} (:github w)]
      (or (:text (try (js-await (github/merge-base github/taxonomy-repo main sha))
                      (catch :default e (when-not (= 404 (.-status e)) (throw e)))))
          (throw (js/Error. (str repo " has no taxonomy in common with " main " of " github/taxonomy-repo
                                 ", so its changes cannot be told from what it lacks. Open " main
                                 " instead, compare it with this workspace, and bring in the changes to save.")))))
    (= "bundled" (:kind w)) (:text w)
    :else nil))

(defn ^:async on-main
  "The workspace's changes replayed on main as it is now, so a save undoes nothing merged since
  the workspace's file was made: {:db :theirs}, a database of the result and how many changes
  main brought. nil when the workspace is saved as it is: main holds no taxonomy yet, or
  the workspace is a file from disk. The workspace itself is not changed."
  [w {:keys [sha main]}]
  (when-let [main-text (js-await (github/yaml-at github/taxonomy-repo sha))]
    (when-let [text (js-await (start-text w main))]
      (let [base (:db (js-await (import/import-yaml text)))]
        (try
          (let [goal (:db (js-await (import/import-yaml main-text)))
                r (replay/replay! base (:conn w) goal)]
            (if (:ok r)
              {:db goal :theirs (:theirs r)}
              (let [log (changelog/change-log (:clashes r) (kind-in [(:conn w) base]))]
                (.close goal)
                (throw (js/Error.
                        (str "Nothing was saved. " main " has changed since this file was made, and "
                             (if (seq log)
                               (str "these changes of yours touch what changed there: " (.join log " "))
                               (str "your changes no longer fit it: " (:error r)))
                             " Open " main ", compare it with this workspace, and bring in the changes to keep."))))))
          (finally (.close base)))))))

(defn ^:async save-new!
  "Saves the workspace on a new branch. Where that starts at main, what main brought is taken
  into the workspace once the commit is made."
  [w branch message]
  (let [start (js-await (github/new-branch-start (:github w)))
        replayed (when (:main start) (js-await (on-main w start)))
        text (export/export-yaml (if replayed (:db replayed) (:conn w)) "sugared")
        brought (when replayed (replay/difference (:conn w) (:db replayed)))]
    (some-> replayed :db .close)
    (let [r (js-await (github/commit-new! start branch text message))]
      (when brought
        (let [taken (replay/take-in! (:conn w) brought)]
          (aset w "model" nil)
          (when-not (:ok taken)
            ;; only an edit made while the save ran can be in its way
            (throw (js/Error. (str "The save itself was made, on " branch " in " (:repo r) ", but what you changed while it ran does not fit it. Open "
                                   branch " to go on from there."))))))
      (saved! w text false r)
      (assoc r :theirs (or (:theirs replayed) 0)))))

(defn ^:async open-pull!
  "Opens a pull request from the workspace's branch, with its change log since the branch
  left the taxonomy repository's default branch as the description. From then on the
  workspace measures its changes from there."
  [w title]
  (let [{:keys [repo branch]} (:branch w)
        {:keys [text base]} (js-await (github/pull-base repo branch))
        base-db (when text (try (:db (js-await (import/import-yaml text))) (catch :default _ nil)))
        log (when base-db
              (try (changelog/change-log (diff/diff base-db (:conn w)) (kind-in [(:conn w) base-db]))
                   (finally (.close base-db))))
        info (js-await (github/open-pull! {:repo repo :branch branch :base base :title title
                                           :body (pull-request-body log)}))]
    (some-> (:base w) .close)
    (aset w "base" nil)
    (aset w "baseText" (when log text))
    (aset w "pull" {:repo (:repo info) :number (:number info) :author (:author info)})
    info))

(defn ^:async handle
  "The response to one request"
  [req]
  (let [id (.-id req)
        db (.-db req)]
    (try
      (case (.-tag req)
        "Open" (let [_ (.set opening db id)
                     src (js-await (source-text (.-source req)))
                     {:keys [text github]} src
                     result (try (js-await (import/import-yaml text))
                                 (catch :default e
                                   (throw (if (and github (.endsWith (:path github) ".json"))
                                            (js/Error. (str (:repo github) " holds only " (:path github)
                                                            ", which is not in the form the editor reads (" (.-message e)
                                                            "). Open the bundled file and save it to GitHub to add "
                                                            github/taxonomy-file " beside it."))
                                            e))))]
                 (let [{:keys [branch default baseText pull]} src
                       ;; a base the editor cannot read (the JSON from before the YAML
                       ;; conversion) leaves the changes measured from the head
                       base (when baseText
                              (try (:db (js-await (import/import-yaml baseText)))
                                   (catch :default _ nil)))
                       readable (when base baseText)]
                   (if (not= id (.get opening db))
                     (do (.close (:db result))
                         (some-> base .close)
                         {:tag "Nothing" :id id})
                     (do
                       (.delete opening db)
                       (when-let [old (.get workspaces db)] (close-all! old))
                       (.set workspaces db {:conn (:db result) :text text :model nil :kind (.-kind (.-source req)) :github github
                                            :branch branch :baseText readable :base base
                                            :pull (when pull {:repo (:repo pull) :number (:number pull) :author (:author pull)})})
                       {:tag "Opened" :id id :problems (:problems result)
                        :commit (:sha github) :path (:path github)
                        :branch (when (and branch (not default)) branch)
                        :pull pull
                        :baseUnreadable (and (some? baseText) (nil? readable))}))))
        "SignIn" (let [user (js-await (github/sign-in! (.-token req)))]
                   (assoc user :tag "SignedIn" :id id))
        "SignOut" (do (github/sign-out!) {:tag "SignedOut" :id id})
        "Forks" {:tag "Forks" :id id :forks (js-await (github/forks))}
        "Refs" (assoc (js-await (github/refs (.-owner req) (.-repo req))) :tag "Refs" :id id)
        "Save" (let [w (workspace db)
                     onto (.-onto req)
                     ;; only the author commits onto a pull request's branch; a reviewer saves
                     ;; to a branch of their own
                     _ (when (and onto (:pull w) (not= (:author (:pull w)) (github/signed-in)))
                         (throw (js/Error. (str "Only " (:author (:pull w)) ", who opened the pull request, commits to its branch here. Save to a new branch instead."))))
                     message (.trim (.-message req))
                     r (if onto
                         (let [text (export/export-yaml (:conn w) "sugared")
                               r (js-await (github/commit-onto! (:branch w) (:sha (:github w)) text message))]
                           (saved! w text true r)
                           (assoc r :theirs 0))
                         (js-await (save-new! w (.trim (or (.-branch req) "")) message)))]
                 (assoc r :tag "Saved" :id id :problems (checks/run (:conn w) nil) :history (history (:conn w))))
        ;; a workspace is known by its source, which a save or a new pull request changes
        "Rename" (let [w (workspace db)]
                   (.delete workspaces db)
                   (.set workspaces (.-to req) w)
                   {:tag "Renamed" :id id})
        "OpenPull" (assoc (js-await (open-pull! (workspace db) (.trim (.-title req)))) :tag "Pull" :id id)
        "Pull" (assoc (js-await (github/pull (.-repo req) (.-number req))) :tag "Pull" :id id)
        "Pulls" {:tag "Pulls" :id id :pulls (js-await (github/pulls))}
        "Review" (let [w (workspace db)]
                   (assoc (js-await (github/review! (.-repo req) (.-number req) (:sha (:github w)) (.-event req) (.trim (or (.-body req) ""))))
                          :tag "Pull" :id id))
        "Merge" (let [w (workspace db)]
                  (assoc (js-await (github/merge! (.-repo req) (.-number req) (:sha (:github w)))) :tag "Pull" :id id))
        "Close" (do (.delete opening db)
                    (when-let [w (.get workspaces db)] (close-all! w))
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
        ;; source is null for a file that is no longer open, which cannot be read again
        "Compare" (assoc (js-await (compare (workspace db) (.-otherDb req) (.-source req))) :tag "Compared" :id id)
        "BringIn" (let [w (workspace db)]
                    (edit-result id (:conn w)
                                 (changed! w (js-await (bring-in! w (.-otherDb req) (.-source req) (.-dropped req) (.-expected req))))))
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
