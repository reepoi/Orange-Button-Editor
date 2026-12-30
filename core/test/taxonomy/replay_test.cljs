(ns taxonomy.replay-test
  (:require ["node:test" :refer [test]]
            ["node:assert/strict" :as assert]
            [taxonomy.helpers :as h]
            [taxonomy.import :as import]
            [taxonomy.export :as export]
            [taxonomy.edit :as edit]
            [taxonomy.diff :as diff]
            [taxonomy.replay :as replay]))

(defn ^:async edited
  "The master file with edits made on it, which name schemas"
  [edits]
  (let [db (:db (js-await (import/import-yaml h/master-text)))]
    (doseq [e edits]
      (let [r (edit/apply! db e)] (assert/ok (:ok r) (:error r))))
    db))

(defn ^:async replayed
  "[result text]: my edits replayed on a file with theirs, and what that file is then"
  [mine theirs]
  (let [base (js-await (edited []))
        m (js-await (edited mine))
        t (js-await (edited theirs))
        r (replay/replay! base m t)
        text (export/export-yaml t)]
    (doseq [db [base m t]] (.close db))
    [r text]))

(defn ^:async text-of [edits]
  (let [db (js-await (edited edits)) text (export/export-yaml db)] (.close db) text))

(def describe {:tag "SetDescription" :id "ACInput" :text "Mine."})
(def create {:tag "CreateSchema" :name "NewSchema" :kind "object" :references []})

(defn ^:async stands
  "Both sides' edits are in the result, as if made one after the other"
  [mine theirs]
  (let [[r text] (js-await (replayed mine theirs))]
    (assert/ok (:ok r) (or (:error r) (js/JSON.stringify (:clashes r))))
    (assert/equal text (js-await (text-of (concat theirs mine))))
    r))

(defn ^:async clashes
  "The replay is refused for these edits, and the other side is as it was"
  [mine theirs tags]
  (let [[r text] (js-await (replayed mine theirs))]
    (assert/equal (:ok r) false)
    (assert/deepEqual (mapv #(:tag %) (:clashes r)) tags)
    (assert/equal text (js-await (text-of theirs)))))

(test "what was added since the base stays"
      ^:async (fn []
        (let [r (js-await (stands [describe] [create]))]
          (assert/equal (:theirs r) 1))))

(test "taking in a difference makes one file the other, its version too, and leaves Undo alone"
      ^:async (fn []
        (let [mine (js-await (edited [describe]))
              text (.replace (js-await (text-of [describe create])) (js/RegExp. "version: .*") "version: 9.9.9")
              goal (:db (js-await (import/import-yaml text)))]
          (assert/ok (:ok (replay/take-in! mine (replay/difference mine goal))))
          (assert/equal (export/export-yaml mine) text)
          (assert/ok (:ok (edit/undo! mine)))
          (assert/ok (nil? (edit/undo! mine)))
          (doseq [db [mine goal]] (.close db)))))

(test "with nothing new on the other side the result is my file"
      ^:async (fn []
        (let [r (js-await (stands [describe create] []))]
          (assert/equal (:theirs r) 0))))

(test "different parts of one schema both stand, also when I renamed it"
      ^:async (fn []
        (js-await (stands [describe] [{:tag "SetUsageTips" :id "ACInput" :text "Theirs."}]))
        (js-await (stands [{:tag "RenameSchema" :id "ACInput" :name "ACInputs"}]
                          [{:tag "SetUsageTips" :id "ACInput" :text "Theirs."}]))))

(test "the same change on both sides is made once"
      ^:async (fn []
        (let [[r text] (js-await (replayed [create describe] [create]))]
          (assert/ok (:ok r))
          (assert/equal text (js-await (text-of [create describe]))))))

(test "one text changed two ways clashes, also when I renamed the schema, which a diff then sees as deleted"
      ^:async (fn []
        (let [theirs [{:tag "SetDescription" :id "ACInput" :text "Theirs."}]]
          (js-await (clashes [describe] theirs ["SetDescription"]))
          (js-await (clashes [describe {:tag "RenameSchema" :id "ACInput" :name "ACInputs"}] theirs ["DeleteSchema"])))))

(test "editing what the other side deleted or renamed clashes"
      ^:async (fn []
        (js-await (clashes [{:tag "SetDescription" :id "Receiver" :text "Mine."}]
                           [{:tag "DeleteSchema" :id "Receiver"}] ["SetDescription"]))
        (js-await (clashes [describe] [{:tag "RenameSchema" :id "ACInput" :name "ACInputs"}] ["SetDescription"]))))

(test "deleting what the other side edited, or began to use, clashes"
      ^:async (fn []
        (js-await (clashes [{:tag "DeleteSchema" :id "Receiver"}]
                           [{:tag "SetDescription" :id "Receiver" :text "Theirs."}] ["DeleteSchema"]))
        (js-await (clashes [{:tag "DeleteSchema" :id "ACInput"}]
                           [create {:tag "AddReference" :parent "NewSchema" :relation "properties" :child "ACInput"}]
                           ["DeleteSchema"]))))

(test "one name given to two different schemas clashes"
      ^:async (fn []
        (js-await (clashes [create]
                           [{:tag "CreateSchema" :name "NewSchema" :kind "array" :references [{:relation "allOf" :child "ACInput"}]}]
                           ["CreateSchema"]))))
