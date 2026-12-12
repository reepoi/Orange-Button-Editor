(ns taxonomy.diff-test
  (:require ["node:test" :refer [test]]
            ["node:assert/strict" :as assert]
            ["fast-check$default" :as fc]
            ["js-yaml$default" :as yaml]
            [taxonomy.helpers :as h]
            [taxonomy.import :as import]
            [taxonomy.export :as export]
            [taxonomy.edit :as edit]
            [taxonomy.diff :as diff]))

(defn ^:async diff-texts [base-text target-text]
  (let [{base :db} (js-await (import/import-yaml base-text))
        {target :db} (js-await (import/import-yaml target-text))
        edits (diff/diff base target)]
    (.close target)
    [base edits]))

(test "a file has no differences from itself"
      ^:async (fn []
        (let [[base edits] (js-await (diff-texts h/master-text h/master-text))]
          (assert/deepEqual edits [])
          (.close base))))

(test "a renamed schema is one rename, with the references to it following"
      ^:async (fn []
        (let [target (.replaceAll h/master-text (js/RegExp. "\\bPowerACMax\\b" "g") "PowerACMaximum")
              [base edits] (js-await (diff-texts h/master-text target))]
          (assert/deepEqual edits [{:tag "RenameSchema" :id "PowerACMax" :name "PowerACMaximum"}])
          (.close base))))

(test "a schema whose kind changed is deleted and created again"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              id (.selectValue db "SELECT id FROM schema WHERE name = 'Receiver'")]
          ;; Receiver is a bare type: object (an item type); make it an object instead
          (assert/ok (:ok (edit/apply! db {:tag "DeleteSchema" :id id})))
          (assert/ok (:ok (edit/apply! db {:tag "CreateSchema" :name "Receiver" :kind "object" :references []})))
          (let [target (export/export-yaml db)
                [base edits] (js-await (diff-texts h/master-text target))]
            (assert/deepEqual (mapv #(:tag %) edits) ["DeleteSchema" "CreateSchema"])
            (assert/ok (:ok (diff/apply-diff! base edits)))
            (assert/equal (export/export-yaml base) target)
            (.close base))
          (.close db))))

(test "property: applying diff(base, target) to the base gives the target's bytes, and one undo takes it back"
      ^:async (fn []
        (js-await
         (fc/assert
          (fc/asyncProperty
           h/sample-doc (fc/array h/intent #js {:minLength 1 :maxLength 25})
           ^:async (fn [doc intents]
             (let [base-text (js-await (h/round-trip (yaml/dump doc export/yaml-options)))
                   {:keys [db]} (js-await (import/import-yaml base-text))]
               (doseq [i intents]
                 (when-let [e (h/realize db i)] (edit/apply! db e)))
               (let [target-text (export/export-yaml db)
                     [base edits] (js-await (diff-texts base-text target-text))
                     r (diff/apply-diff! base edits)]
                 (.close db)
                 (assert/ok (:ok r) (str (:error r) "\n" (js/JSON.stringify edits)))
                 (assert/equal (export/export-yaml base) target-text)
                 (when (seq edits)
                   (assert/ok (:ok (edit/undo! base)))
                   (assert/equal (export/export-yaml base) base-text))
                 (.close base)))))
          (clj->js (h/fc-options 30))))))
