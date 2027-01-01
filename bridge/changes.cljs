(ns changes
  "What the Changes view shows and does: the workspace's own changes and taking them back, and
  comparing it with another taxonomy and bringing in what that has."
  (:require ["../core/out/taxonomy/import.mjs" :as import]
            ["../core/out/taxonomy/diff.mjs" :as diff]
            ["../core/out/taxonomy/changelog.mjs" :as changelog]
            [source :as source]
            [workspace :as workspace]))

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

(defn kind-in
  "A schema's kind by name, looked up in each database in turn"
  [conns]
  (fn [n] (some #(.selectValue % "SELECT kind FROM schema WHERE name = ?" #js [n]) conns)))

(defn- listed
  "A list of edits as the Changes view shows it: with what goes with each, and its change log"
  [edits kind-of]
  (let [{:keys [needs needed-by]} (diff/links edits)]
    {:edits edits :needs needs :neededBy needed-by :log (changelog/change-log edits kind-of)}))

(defn ^:async changes
  "The workspace's changes since it was opened: the edits that turn its source into it, what
  each depends on, the change log, and the names of the schemas changed"
  [w]
  (let [base (js-await (workspace/conn-of (workspace/measured-from w)))
        saved (js-await (workspace/conn-of (:saved w)))
        ;; nothing waits from here on, so both are of the workspace as it is now
        edits (diff/diff base (:conn w))
        unsaved (if (:base w) (count (diff/diff saved (:conn w))) (count edits))]
    (workspace/counted! w unsaved)
    (assoc (listed edits (kind-in [(:conn w) base]))
           :changed (changed-names edits)
           :unsaved unsaved)))

(defn- same-edits?
  "Whether the edits are the ones listed, so an index into either means the same change"
  [edits listed]
  (= (js/JSON.stringify edits) (js/JSON.stringify listed)))

(defn ^:async revert!
  "Takes back the changes at the given indexes, and every change that depends on them, as
  one edit, which undo can bring back. The goal is the source with the other changes; the
  edits that turn the workspace into it are applied together. Refused when the changes are no
  longer the ones listed."
  [w indexes listed]
  (let [from (workspace/measured-from w)
        base (js-await (workspace/conn-of from))
        goal (:db (js-await (import/import-yaml (:text from))))]
    ;; nothing waits from here on, so an edit is before all of it or after
    (try
      (let [edits (diff/diff base (:conn w))]
        (if-not (same-edits? edits listed)
          {:ok false :error "The changes have changed since they were listed; look at them again." :problems []}
          (let [built (diff/apply-diff! goal (:kept (diff/drop-edits edits indexes)))]
            (if-not (:ok built)
              {:ok false :error (str "The other changes do not stand without these: " (:error built)) :problems []}
              (workspace/edit! w (fn [conn] (diff/apply-diff! conn (diff/diff conn goal))))))))
      (finally (.close goal)))))

(defn ^:async other-of
  "The database a workspace is compared with: the open workspace named other-db, as it is
  now, or else the one from its source, imported, kept for the next comparison"
  [w other-db from]
  (if-let [o (workspace/find-open other-db)]
    (:conn o)
    (if (= other-db (:db (:other w)))
      (:conn (:other w))
      (do
        (when-not from
          (throw (js/Error. "That file is no longer open. Open it again to compare with it.")))
        (let [conn (:db (js-await (import/import-yaml (:text (js-await (source/read-source from))))))]
          (workspace/compared-with! w other-db conn)
          conn)))))

(defn ^:async compare
  "The edits that would make the workspace match the other taxonomy, what each depends on,
  and their change log"
  [w other-db from]
  (let [other (js-await (other-of w other-db from))]
    (listed (diff/diff (:conn w) other) (kind-in [other (:conn w)]))))

(defn ^:async bring-in!
  "Applies the comparison's edits but the dropped ones, and those that depend on them, as one
  edit, which undo takes back. Refused when they are no longer the ones listed."
  [w other-db from dropped listed]
  (let [edits (diff/diff (:conn w) (js-await (other-of w other-db from)))]
    (if-not (same-edits? edits listed)
      {:ok false :error "One side has changed since the edits were listed; look at them again." :problems []}
      (workspace/edit! w (fn [conn] (diff/apply-diff! conn (:kept (diff/drop-edits edits dropped))))))))
