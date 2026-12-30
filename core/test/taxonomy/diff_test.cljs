(ns taxonomy.diff-test
  (:require ["node:test" :refer [test]]
            ["node:assert/strict" :as assert]
            ["fast-check$default" :as fc]
            ["js-yaml$default" :as yaml]
            [taxonomy.helpers :as h]
            [taxonomy.import :as import]
            [taxonomy.export :as export]
            [taxonomy.edit :as edit]
            [taxonomy.diff :as diff]
            [taxonomy.changelog :as changelog]))

(defn ^:async diff-texts
  "[base-db edits kind-of] for two files; kind-of looks names up in the target, then the base"
  [base-text target-text & [options]]
  (let [{base :db} (js-await (import/import-yaml base-text))
        {target :db} (js-await (import/import-yaml target-text))
        edits (diff/diff base target (or options {:renames true}))
        kind (fn [conn n] (.selectValue conn "SELECT kind FROM schema WHERE name = ?" #js [n]))
        kinds (into {} (for [conn [base target]
                             [n k] (.selectArrays conn "SELECT name, kind FROM schema")]
                         [n k]))]
    (.close target)
    [base edits (fn [n] (get kinds n))]))

(defn- sorted-json [edits] (sort (map #(js/JSON.stringify %) edits)))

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
          ;; Receiver is an item type nothing uses; make it an object instead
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

(test "property: dropping any edits with their dependents leaves a list that applies or is
       rejected by a rule, never by an error, and the dropped edits are exactly what is left to do"
      ^:async (fn []
        (let [outcomes #js {:applied 0 :rule 0}]
          (js-await
           (fc/assert
            (fc/asyncProperty
             h/sample-doc (fc/array h/intent #js {:minLength 1 :maxLength 25})
             (fc/array (fc/boolean) #js {:maxLength 60})
             ^:async (fn [doc intents drops]
               (let [base-text (js-await (h/round-trip (yaml/dump doc export/yaml-options)))
                     {:keys [db]} (js-await (import/import-yaml base-text))]
                 (doseq [i intents]
                   (when-let [e (h/realize db i)] (edit/apply! db e)))
                 (let [target-text (export/export-yaml db)
                       [base edits] (js-await (diff-texts base-text target-text))
                       ;; a rename is not dropped but split, so it is never picked here
                       picked (keep-indexed (fn [i e] (when (and (nth drops i false)
                                                                 (not= "RenameSchema" (:tag e)))
                                                        i))
                                            edits)
                       {:keys [kept dropped]} (diff/drop-edits edits picked)
                       r (diff/apply-diff! base kept)]
                   (.close db)
                   (if (:ok r)
                     (let [;; dropped edits are never renames, so compare with renames left unfolded
                           [_ again] (js-await (diff-texts (export/export-yaml base) target-text
                                                           {:renames false}))]
                       (aset outcomes "applied" (inc (.-applied outcomes)))
                       (assert/deepEqual (sorted-json again) (sorted-json dropped)))
                     (do (aset outcomes "rule" (inc (.-rule outcomes)))
                         (assert/ok (seq (:problems r)) (str "not a rule: " (:error r)))))
                   (.close base)))))
            (clj->js (h/fc-options 30))))
          (when (.. js/process -env -DIFF_STATS) (println "outcomes" (js/JSON.stringify outcomes)))
          (assert/ok (pos? (.-applied outcomes)) "some reduced lists applied"))))

(def chain
  "A new item type with a constant that constrains another primitive, and an edit apart"
  [{:tag "SetDescription" :id "ACInput" :text "Apart."}
   {:tag "CreateSchema" :name "New" :kind "item_type" :references []}
   {:tag "UpsertItemTypeProperty" :id "New" :property {:prop "Value" :json_type "string"}}
   {:tag "UpsertItemTypeProperty" :id "New" :property {:prop "Unit" :json_type "string"}}
   {:tag "UpsertEnumConst" :id "New" :constant {:field "Unit" :const "Digits"}}
   {:tag "UpsertEnumConstProp" :id "New" :field "Unit" :const "Digits" :constraint {:prop "Value" :pattern "^[0-9]+$"}}])

(test "an edit goes with all it needs and all that need it, directly or not"
      (fn []
        (let [{:keys [needs needed-by]} (diff/links chain)]
          (assert/deepEqual needs [[0] [1] [1 2] [1 3] [1 3 4] [1 2 3 4 5]])
          (assert/deepEqual needed-by [[0] [1 2 3 4 5] [2 5] [3 4 5] [4 5] [5]])
          ;; what is dropped with an edit is what it is said to be needed by
          (doseq [i (range (count chain))]
            (assert/deepEqual (:dropped (diff/drop-edits chain [i])) (mapv #(nth chain %) (nth needed-by i)))))))

(test "the change log groups the edits into sentences"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              id (fn [n] (.selectValue db "SELECT id FROM schema WHERE name = ?" #js [n]))
              ok! (fn [e] (let [r (edit/apply! db e)] (assert/ok (:ok r) (:error r))))]
          (ok! {:tag "CreateSchema" :name "NewProgramName" :kind "element"
                :references [{:relation "allOf" :child (id "StringItemType")}]})
          (ok! {:tag "CreateSchema" :name "NewStartDateTime" :kind "element"
                :references [{:relation "allOf" :child (id "StringItemType")}
                             {:relation "allOf" :child (id "DateTimeItemType")}]})
          (ok! {:tag "SetDescription" :id (id "NewProgramName") :text "The name of a program"})
          (ok! {:tag "AddReference" :parent (id "Device") :relation "properties" :child (id "NewProgramName")})
          (ok! {:tag "AddReference" :parent (id "Device") :relation "properties" :child (id "NewStartDateTime")})
          (ok! {:tag "RemoveReference" :parent (id "Device") :relation "properties" :child (id "Comments")})
          (ok! {:tag "RenameSchema" :id (id "DeviceTypeItemType") :name "DeviceKindItemType"})
          (ok! {:tag "RemoveEnumConst" :id (id "MassUnitItemType") :field "Unit" :const "Gt"})
          (ok! {:tag "RemoveEnumConst" :id (id "MassItemType") :field "Unit" :const "Gt"})
          (ok! {:tag "SetDescription" :id (id "PowerACMax") :text "Changed"})
          (ok! {:tag "SetDescription" :id (id "Mass") :text "Changed"})
          (ok! {:tag "DeleteSchema" :id (id "Albedo")})
          (ok! {:tag "SetDeprecated" :id (id "Devices") :deprecated true})
          (ok! {:tag "SetDeprecated" :id (id "NewProgramName") :deprecated true})
          (let [[base edits kind-of] (js-await (diff-texts h/master-text (export/export-yaml db)))]
            (assert/deepEqual (changelog/change-log edits kind-of)
                              ["Adds NewProgramName and NewStartDateTime elements"
                               "Removes Albedo"
                               "DeviceTypeItemType renamed DeviceKindItemType"
                               "Device: adds members NewProgramName and NewStartDateTime; removes member Comments"
                               "MassItemType: removes unit Gt"
                               "MassUnitItemType: removes unit Gt"
                               "Updates descriptions of Mass and PowerACMax"
                               "Deprecates Devices and NewProgramName"])
            (.close base))
          (.close db))))
