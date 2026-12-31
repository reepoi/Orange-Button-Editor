(ns bridge
  "The bridge between the Elm app and the taxonomy core (design doc, Architecture, Port
  protocol). Elm sends requests on one port and gets responses on another; each carries the
  request's id, and each request about a workspace names its database in db."
  (:require ["../core/out/taxonomy/checks.mjs" :as checks]
            ["../core/out/taxonomy/edit.mjs" :as edit]
            ["../core/out/taxonomy/example.mjs" :as example]
            ["../core/out/taxonomy/export.mjs" :as export]
            ["../core/out/taxonomy/queries.mjs" :as queries]
            ["../core/out/taxonomy/resolve.mjs" :as resolve]
            [changes :as changes]
            [deliver :as deliver]
            [github :as github]
            [saving :as saving]
            [source :as source]
            [workspace :as workspace]))

(defn- workspace-of [req] (workspace/named (.-db req)))

(defn- state
  "What an answer that changed a workspace says of it: every problem in it, which a full check
  finds in tens of milliseconds, so the list's markers stay current, and what can be undone"
  [w]
  {:problems (checks/run (:conn w) nil) :history (workspace/history w)})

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
  [id w result]
  (workspace/edited! w)
  (cond (nil? result) {:tag "Nothing" :id id}
        (:ok result) {:tag "Applied" :id id :warnings (:warnings result)
                      :problems (checks/run (:conn w) nil) :history (workspace/history w)}
        :else {:tag "Failed" :id id :error (friendly (:error result)) :problems (:problems result)}))

(defn- edit-result
  "The answer to an edit, undo or redo"
  [w result]
  (workspace/edited! w)
  (cond (nil? result) {:tag "Nothing"}
        (:ok result) (assoc (state w) :tag "Applied" :warnings (:warnings result))
        :else {:tag "Failed" :error (friendly (:error result)) :problems (:problems result)}))

(defn- ^:async open [req]
  (let [db (.-db req)
        id (.-id req)
        _ (workspace/opening! db id)
        src (js-await (source/read-source (.-source req)))
        result (js-await (source/import-text src))
        ;; without a base the editor can read, the changes are measured from the head
        base (js-await (source/import-base (:baseText src)))
        {:keys [github branch default pull baseText]} src]
    (if-not (workspace/opening? db id)
      (do (.close (:db result))
          (some-> base .close)
          {:tag "Nothing"})
      (do (workspace/opened! db (.-kind (.-source req)) src (:db result) base)
          {:tag "Opened" :problems (:problems result)
           ;; null, not left out, for what the source does not have
           :commit (or (:sha github) nil) :path (or (:path github) nil)
           :branch (when (and branch (not default)) branch)
           :pull (or pull nil)
           :baseUnreadable (and (some? baseText) (nil? base))}))))

(defn- ^:async save [req]
  (let [w (workspace-of req)
        message (.trim (.-message req))
        saved (js-await (if (.-onto req)
                          (saving/save-onto! w message)
                          (saving/save-new! w (.trim (.-branch req)) message)))]
    (merge saved (state w) {:tag "Saved"})))

(defn- ^:async example-answer
  "depth null is the whole example"
  [req]
  (let [{:keys [value collapsed]} (example/generate-in (workspace/taxonomy-model (workspace-of req))
                                                       (.-schema req) (.-seed req) (.-depth req) (.-open req))
        how (.-deliver req)]
    (if how
      (do (js-await (deliver/deliver! how (js/JSON.stringify value nil 2) (str (.-schema req) "-example.json") "application/json"))
          {:tag "Delivered"})
      {:tag "Example" :value value :collapsed collapsed})))

(defn- ^:async definition-answer
  "The OpenAPI tab's definition"
  [req]
  (let [w (workspace-of req)
        {:keys [yaml lines]} (resolve/definition-in (:conn w) (workspace/taxonomy-model w) (.-schema req))
        how (.-deliver req)]
    (if how
      (do (js-await (deliver/deliver! how yaml (str (.-schema req) "-openapi.yaml") "application/yaml"))
          {:tag "Delivered"})
      {:tag "Definition" :lines lines})))

(def handlers
  "A request's tag -> what answers it, but for the id"
  {"SignIn" ^:async (fn [req] (assoc (js-await (github/sign-in! (.-token req))) :tag "SignedIn"))
   "SignOut" (fn [_] (github/sign-out!) {:tag "SignedOut"})
   "Forks" ^:async (fn [_] {:tag "Forks" :forks (js-await (github/forks))})
   "Refs" ^:async (fn [req] (assoc (js-await (github/refs (.-owner req) (.-repo req))) :tag "Refs"))
   "Pulls" ^:async (fn [_] {:tag "Pulls" :pulls (js-await (github/pulls))})

   "Open" open
   "Close" (fn [req] (workspace/close! (.-db req)) {:tag "Closed"})
   "Rename" (fn [req] (workspace/rename! (.-db req) (.-to req)) {:tag "Renamed"})

   "Query" (fn [req] {:tag "Rows" :rows (queries/run (:conn (workspace-of req)) (.-query req))})
   "Example" example-answer
   "Definition" definition-answer

   "Apply" (fn [req] (let [w (workspace-of req)] (edit-result w (edit/apply! (:conn w) (.-edit req)))))
   "Undo" (fn [req] (let [w (workspace-of req)] (edit-result w (edit/undo! (:conn w)))))
   "Redo" (fn [req] (let [w (workspace-of req)] (edit-result w (edit/redo! (:conn w)))))

   "Changes" ^:async (fn [req] (assoc (js-await (changes/changes (workspace-of req))) :tag "Changes"))
   "Revert" ^:async (fn [req]
                      (let [w (workspace-of req)]
                        (edit-result w (js-await (changes/revert! w (.-indexes req) (.-expected req))))))
   ;; source is null for a file that is no longer open, which cannot be read again
   "Compare" ^:async (fn [req]
                       (assoc (js-await (changes/compare (workspace-of req) (.-otherDb req) (.-source req))) :tag "Compared"))
   "BringIn" ^:async (fn [req]
                       (let [w (workspace-of req)]
                         (edit-result w (js-await (changes/bring-in! w (.-otherDb req) (.-source req) (.-dropped req) (.-expected req))))))

   "Save" save
   "OpenPull" ^:async (fn [req] (assoc (js-await (saving/open-pull! (workspace-of req) (.trim (.-title req)))) :tag "Pull"))
   "Pull" ^:async (fn [req] (assoc (js-await (github/pull (.-repo req) (.-number req))) :tag "Pull"))
   ;; a review and a merge are of the commit the workspace shows
   "Review" ^:async (fn [req]
                      (let [sha (:sha (:github (workspace-of req)))]
                        (assoc (js-await (github/review! (.-repo req) (.-number req) sha (.-event req) (.trim (.-body req)))) :tag "Pull")))
   "Merge" ^:async (fn [req]
                     (let [sha (:sha (:github (workspace-of req)))]
                       (assoc (js-await (github/merge! (.-repo req) (.-number req) sha)) :tag "Pull")))

   "Copy" ^:async (fn [req] (js-await (deliver/copy! (.-text req))) {:tag "Delivered"})
   "Export" (fn [req]
              (deliver/download! (export/export-yaml (:conn (workspace-of req)) (.-form req)) (.-filename req) "application/yaml")
              {:tag "Delivered"})})

(defn ^:async handle
  "The response to one request, which carries its id"
  [req]
  (assoc (try
           (let [answer (or (get handlers (.-tag req))
                            (throw (js/Error. (str "Unknown request " (.-tag req)))))]
             (js-await (answer req)))
           (catch :default e
             {:tag "Failed" :error (or (.-message e) (str e)) :problems []}))
         :id (.-id req)))
