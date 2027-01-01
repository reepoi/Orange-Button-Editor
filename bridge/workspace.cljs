(ns workspace
  "The open workspaces, and the only code that sets what one holds: a request that changes a
  workspace says here what happened to it."
  (:require ["../core/out/taxonomy/import.mjs" :as import]
            ["../core/out/taxonomy/export.mjs" :as export]
            ["../core/out/taxonomy/model.mjs" :as model]
            [github :as github]))

;; A file: a taxonomy's text, and that text as a database, imported on first use

(defn- file
  "conn is the text's database, when it is imported already. :conn holds a promise of it, so
  requests that need it at once share one import."
  [text conn]
  {:text text :conn (when conn (js/Promise.resolve conn))})

(defn- ^:async import-conn [f]
  (try (:db (js-await (import/import-yaml (:text f))))
       (catch :default e
         ;; the next request tries again
         (aset f "conn" nil)
         (throw e))))

(defn conn-of
  "A promise of the file's database"
  [f]
  (when-not (:conn f) (aset f "conn" (import-conn f)))
  (:conn f))

(defn- close-file! [f]
  (some-> f :conn (.then #(.close %) (fn [_] nil))))

;; Workspaces

(def ^:private workspaces
  "db name -> the workspace:
  :conn its database
  :saved the file it was opened from or last saved as, which tells whether there is anything
    to save
  :base for a pull request, the file where its branch left the base
  :model the taxonomy read into maps for examples and resolved definitions, kept until the
    next edit
  :kind the kind of source it was opened from, as read-source reads it
  :github for a GitHub source the repository, commit and file it came from or was saved as
  :branch {:repo :branch} the branch a save can commit to, :pull {:repo :number :author} its
    pull request
  :unsaved how many changes it holds that are not saved, as last counted; nil after an edit
  :saving whether it is being saved, while which it cannot be edited
  :other {:db :conn} what it is compared with, when that is not an open workspace: imported
    once, and kept until it is compared with something else"
  (js/Map.))

(def ^:private opening
  "db name -> the id of the Open request loading it. A request that is no longer the one here
  when its file has loaded was closed, or asked for again, and what it loaded is discarded."
  (js/Map.))

(defn find-open [db] (.get workspaces db))

(defn named [db]
  (or (find-open db) (throw (js/Error. (str "No open workspace named " db)))))

(defn- close-all! [w]
  (.close (:conn w))
  (close-file! (:saved w))
  (close-file! (:base w))
  (some-> (:other w) :conn .close))

(defn- pull-of [info]
  {:repo (:repo info) :number (:number info) :author (:author info)})

(defn opening! [db id] (.set opening db id))

(defn opening?
  "Whether the request is still the one opening the workspace"
  [db id]
  (= id (.get opening db)))

(defn opened!
  "Its file has loaded: conn is what was read from source, and base-conn the base's text
  imported, nil when there is none the editor can read"
  [db kind {:keys [text github branch baseText pull]} conn base-conn]
  (.delete opening db)
  (some-> (find-open db) close-all!)
  (.set workspaces db {:conn conn :saved (file text nil) :base (when base-conn (file baseText base-conn))
                       :model nil :saving false :kind kind :github github :branch branch
                       :pull (when pull (pull-of pull))}))

(defn close! [db]
  (.delete opening db)
  (some-> (find-open db) close-all!)
  (.delete workspaces db))

(defn rename!
  "A workspace is known by its source, which a save or a new pull request changes"
  [db to]
  (let [w (named db)]
    (.delete workspaces db)
    (.set workspaces to w)))

;; What a workspace knows

(defn measured-from
  "The file its changes are measured from: for a pull request where its branch left the base,
  otherwise the workspace as last saved"
  [w]
  (or (:base w) (:saved w)))

(defn taxonomy-model [w]
  (or (:model w)
      (let [m (model/model (:conn w))]
        (aset w "model" m)
        m)))

(defn history
  "How many edits can be undone and redone"
  [w]
  {:undo (.selectValue (:conn w) "SELECT count(*) FROM edit_log WHERE undone = 0")
   :redo (.selectValue (:conn w) "SELECT count(*) FROM edit_log WHERE undone = 1")})

(defn unsaved?
  "Whether any workspace has changes not saved, for the warning before the page unloads: as
  last counted, or after an edit whether it has edits in effect"
  []
  (some (fn [w] (pos? (if (some? (:unsaved w)) (:unsaved w) (:undo (history w)))))
        (js/Array.from (.values workspaces))))

;; What happens to a workspace

(defn edit!
  "Every change the person makes goes through here. f is given the workspace's database, and
  makes an edit, undo or redo without waiting. Its result, which is nil or not :ok when it
  changed nothing. Refused while the workspace is being saved: what is saved is then what the
  person sees, and what the save brings in fits."
  [w f]
  (when (:saving w)
    (throw (js/Error. "This is being saved to GitHub. It can be edited again once that is done.")))
  (let [result (f (:conn w))]
    (when (:ok result)
      ;; the taxonomy model no longer matches, and what is unsaved is to be counted again
      (aset w "model" nil)
      (aset w "unsaved" nil))
    result))

(defn ^:async saving!
  "Runs f, which saves the workspace, while it cannot be edited"
  [w f]
  (when (:saving w) (throw (js/Error. "This is already being saved to GitHub.")))
  (aset w "saving" true)
  (try (js-await (f))
       (finally (aset w "saving" false))))

(defn taken-in!
  "After a save brought in what others made: the model no longer matches, but nothing the
  person did is new"
  [w]
  (aset w "model" nil))

(defn exported
  "The text to save of a workspace's database"
  [conn]
  (export/export-yaml conn "sugared"))

(defn counted! [w unsaved] (aset w "unsaved" unsaved))

(defn compared-with!
  "Keeps the database of what it is compared with, in place of the last one"
  [w db conn]
  (some-> (:other w) :conn .close)
  (aset w "other" {:db db :conn conn}))

(defn saved-onto!
  "Saved on the branch it is on: text is its saved state, at the new commit"
  [w text {:keys [repo branch sha]}]
  (close-file! (:saved w))
  (aset w "saved" (file text nil))
  (aset w "unsaved" 0)
  (aset w "github" {:repo repo :sha sha :path github/taxonomy-file})
  (aset w "branch" {:repo repo :branch branch}))

(defn- measure-from! [w base]
  (close-file! (:base w))
  (aset w "base" base))

(defn saved-as-new!
  "Saved on a new branch. A pull request's workspace becomes that branch's: its changes are
  measured from the commit, as any branch's are."
  [w text commit]
  (saved-onto! w text commit)
  (measure-from! w nil)
  (aset w "pull" nil))

(defn pull-opened!
  "It is a pull request from now on, whose changes are measured from base-text, where its
  branch left the base; nil when the editor cannot read what is there"
  [w info base-text]
  (measure-from! w (when base-text (file base-text nil)))
  (aset w "pull" (pull-of info)))
