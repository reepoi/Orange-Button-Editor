(ns taxonomy.replay
  "Replay (design doc, GitHub integration, Saving): the edits that made one file from its base,
  made again on a newer version of that base. Where both sides changed the same thing it
  gives the edits that clash instead, so neither side's work is ever overwritten unseen."
  (:require [taxonomy.db :as db]
            [taxonomy.diff :as diff]
            [taxonomy.edit :as edit]))

(defn- target
  "What an edit changes, as a path from its schema down: a longer path is a part of what a
  shorter one names"
  [e]
  (let [json js/JSON.stringify
        id (:id e)]
    (case (:tag e)
      "CreateSchema" [(:name e)]
      "DeleteSchema" [id]
      "RenameSchema" [id "name"]
      ("AddReference" "RemoveReference") [(:parent e) "reference" (:relation e) (:child e)]
      "UpsertItemTypeProperty" [id "primitive" (:prop (:property e))]
      "RemoveItemTypeProperty" [id "primitive" (:prop e)]
      "UpsertEnumConst" [id "primitive" (:field (:constant e)) (json (:const (:constant e)))]
      "RemoveEnumConst" [id "primitive" (:field e) (json (:const e))]
      "UpsertEnumConstProp" [id "primitive" (:field e) (json (:const e)) (:prop (:constraint e))]
      "RemoveEnumConstProp" [id "primitive" (:field e) (json (:const e)) (:prop e)]
      [id (:tag e)])))

(defn- old-names
  "The edits with every schema by the name it had before they renamed it, so both sides' edits
  name one schema alike"
  [edits]
  (let [old (into {} (for [e edits :when (= "RenameSchema" (:tag e))] [(:name e) (:id e)]))
        name-of #(get old % %)]
    (mapv (fn [e]
            (if (= "RenameSchema" (:tag e))
              e
              (reduce (fn [e k] (if (some? (get e k)) (assoc e k (name-of (get e k))) e)) e [:id :parent :child])))
          edits)))

(defn- within? [path other]
  (and (<= (count path) (count other))
       (every? true? (map = path other))))

(defn- whole?
  "Whether an edit is about everything its target holds, not only the target itself"
  [e]
  (contains? #{"CreateSchema" "DeleteSchema" "RemoveItemTypeProperty" "RemoveEnumConst"} (:tag e)))

(defn- mentions? [e name]
  (or (= name (:id e)) (= name (:parent e)) (= name (:child e))))

(defn- clash?
  "Whether two different edits, one from each side, cannot both stand"
  [mine theirs]
  (let [m (target mine)
        t (target theirs)]
    (or (= (js/JSON.stringify m) (js/JSON.stringify t))
        (and (whole? mine) (within? m t))
        (and (whole? theirs) (within? t m))
        ;; a schema one side deletes is used by the other, or the other side renamed it
        (and (= "DeleteSchema" (:tag mine)) (mentions? theirs (:id mine)))
        (and (contains? #{"DeleteSchema" "RenameSchema"} (:tag theirs)) (mentions? mine (:id theirs))))))

(defn plan
  "{:edits :clashes}: of my edits, the ones the other side has not made already, and those of
  them that touch what the other side changed"
  [mine theirs]
  (let [made (set (map #(js/JSON.stringify %) theirs))
        theirs-old (old-names theirs)
        left (filterv (fn [[e _]] (not (contains? made (js/JSON.stringify e))))
                      (map vector mine (old-names mine)))]
    {:edits (mapv first left)
     :clashes (vec (for [[e e-old] left :when (some #(clash? e-old %) theirs-old)] e))}))

(defn replay!
  "Makes mine's edits since base on theirs, a newer version of base, which it changes.
  {:ok true :theirs n}, n being how many edits theirs had, or {:ok false :clashes :error}
  with theirs unchanged."
  [base mine theirs]
  (let [newer (diff/diff base theirs)
        {:keys [edits clashes]} (plan (diff/diff base mine) newer)]
    (if (seq clashes)
      {:ok false :clashes clashes}
      (let [r (diff/apply-diff! theirs edits)]
        (if (:ok r)
          {:ok true :theirs (count newer)}
          {:ok false :clashes [] :error (:error r)})))))

(defn difference
  "All that turns one file into another, for take-in!: the edits, and the fields above the
  schemas (the version among them), which no edit changes"
  [from to]
  {:edits (diff/diff from to)
   :fields (vec (db/rows to "SELECT key, value FROM document_meta" []))})

(defn take-in!
  "Makes a file another one by their difference, as changes that are not the user's own: Undo
  leaves them. The edits' result says whether they could be made."
  [conn {:keys [edits fields]}]
  (let [r (if (seq edits) (edit/apply-unlogged! conn {:tag "Compound" :edits edits}) {:ok true})]
    (when (:ok r)
      (db/run! conn "DELETE FROM document_meta" [])
      (doseq [f fields]
        (db/run! conn "INSERT INTO document_meta (key, value) VALUES (?, ?)" [(:key f) (:value f)])))
    r))
