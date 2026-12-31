(ns saving
  "Saving a workspace to GitHub: onto its branch, or on a new one with its changes replayed on
  main as it is now; and opening a pull request from it."
  (:require ["../core/out/taxonomy/import.mjs" :as import]
            ["../core/out/taxonomy/diff.mjs" :as diff]
            ["../core/out/taxonomy/changelog.mjs" :as changelog]
            ["../core/out/taxonomy/replay.mjs" :as replay]
            [changes :as changes]
            [github :as github]
            [session :as session]
            [source :as source]
            [workspace :as workspace]))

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
    (= "bundled" (:kind w)) (:text (:saved w))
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
              (let [log (changelog/change-log (:clashes r) (changes/kind-in [(:conn w) base]))]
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
  into the workspace once the commit is made, unless that would undo an edit made meanwhile."
  [w branch message]
  (let [start (js-await (github/new-branch-start (:github w)))
        replayed (when (:main start) (js-await (on-main w start)))
        exported (workspace/exported w (if replayed (:db replayed) (:conn w)))
        brought (when replayed (replay/difference (:conn w) (:db replayed)))
        own (when replayed (workspace/exported w (:conn w)))]
    (some-> replayed :db .close)
    (let [r (js-await (github/commit-new! start branch (:text exported) message))]
      (when brought
        (let [before (when (not= (:edits own) (:edits w))
                       (:db (js-await (import/import-yaml (:text own)))))
              ;; nothing waits from here on, so no edit comes between the check and the taking in
              taken (try (if (and before (seq (:clashes (replay/plan (diff/diff before (:conn w)) (:edits brought)))))
                           {:ok false}
                           (replay/take-in! (:conn w) brought))
                         (finally (some-> before .close)))]
          (workspace/taken-in! w)
          (when-not (:ok taken)
            ;; only an edit made while the save ran can be in its way
            (throw (js/Error. (str "The save itself was made, on " branch " in " (:repo r) ", but what you changed while it ran does not fit it. Open "
                                   branch " to go on from there."))))))
      (workspace/saved-as-new! w exported r)
      (assoc r :theirs (or (:theirs replayed) 0)))))

(defn ^:async save-onto!
  "Saves the workspace on the branch it is on"
  [w message]
  ;; only the author commits onto a pull request's branch; a reviewer saves to a branch of their
  ;; own
  (when (and (:pull w) (not= (:author (:pull w)) (session/login)))
    (throw (js/Error. (str "Only " (:author (:pull w)) ", who opened the pull request, commits to its branch here. Save to a new branch instead."))))
  (let [exported (workspace/exported w (:conn w))
        r (js-await (github/commit-onto! (:branch w) (:sha (:github w)) (:text exported) message))]
    (workspace/saved-onto! w exported r)
    (assoc r :theirs 0)))

(defn- pull-request-body
  "The pull request's description: the change log, as the Changes view shows it, or why there
  is none"
  [log]
  (str "## Changes\n\n"
       (cond (nil? log) "The change log starts with the next pull request: the base holds no taxonomy the editor reads."
             (seq log) (.join (.map log #(str "- " %)) "\n")
             :else "No changes to the schemas.")
       "\n\n---\nOpened from the Orange Button Taxonomy Editor.\n"))

(defn ^:async open-pull!
  "Opens a pull request from the workspace's branch, with its change log since the branch
  left the taxonomy repository's default branch as the description: of what is saved, as edits
  since are not in it. From then on the workspace measures its changes from there."
  [w title]
  (let [{:keys [repo branch]} (:branch w)
        saved (js-await (workspace/conn-of (:saved w)))
        {:keys [text base]} (js-await (github/pull-base repo branch))
        base-db (js-await (source/import-base text))
        log (when base-db
              (try (changelog/change-log (diff/diff base-db saved) (changes/kind-in [saved base-db]))
                   (finally (.close base-db))))
        info (js-await (github/open-pull! {:repo repo :branch branch :base base :title title
                                           :body (pull-request-body log)}))]
    (workspace/pull-opened! w info (when log text))
    info))
