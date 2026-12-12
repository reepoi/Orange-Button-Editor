(ns taxonomy.edit-test
  (:require ["node:test" :refer [test]]
            ["node:assert/strict" :as assert]
            ["fast-check$default" :as fc]
            ["js-yaml$default" :as yaml]
            [taxonomy.helpers :as h]
            [taxonomy.import :as import]
            [taxonomy.export :as export]
            [taxonomy.edit :as edit]))

(def ^:private tables
  ["schema" "schema_reference" "item_type_property" "enum_option" "enum_option_prop"
   "unmodelled" "document_meta" "lineage"])

(defn- dump
  "Every row of the model, in a fixed order, for comparing states"
  [conn]
  (into {} (for [t tables
                 :let [n (.selectValue conn (str "SELECT count(*) FROM pragma_table_info('" t "')"))]]
             [t (.selectArrays conn (str "SELECT * FROM " t " ORDER BY "
                                         (.join (vec (range 1 (inc n))) ", ")))])))

(defn- id-of [conn name] (.selectValue conn "SELECT id FROM schema WHERE name = ?" #js [name]))

(defn- ok! [conn e]
  (let [r (edit/apply! conn e)]
    (assert/ok (:ok r) (str (:tag e) ": " (:error r)))
    r))

(defn- undo-all! [conn]
  (loop []
    (when-let [r (edit/undo! conn)]
      (assert/ok (:ok r) (str "undo: " (:error r)))
      (recur))))

(defn- redo-all! [conn]
  (loop []
    (when-let [r (edit/redo! conn)]
      (assert/ok (:ok r) (str "redo: " (:error r)))
      (recur))))

(defn- members
  "The members of an object schema in exported JSON: its own allOf entry's properties"
  [schema]
  (.-properties (.at (.-allOf schema) -1)))

(test "every Edit constructor applies, exports, round-trips and undoes on the real taxonomy"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              start (dump db)
              num (id-of db "NumberItemType")
              mass-unit (id-of db "MassUnitItemType")
              created (ok! db {:tag "CreateSchema" :name "TestMass" :kind "element"
                               :references [{:relation "allOf" :child num}
                                            {:relation "allOf" :child mass-unit}]})
              mass (:id (:edit created))
              color (:id (:edit (ok! db {:tag "CreateSchema" :name "TestColorItemType"
                                         :kind "item_type" :references []})))
              doomed (:id (:edit (ok! db {:tag "CreateSchema" :name "TestDoomedItemType"
                                          :kind "item_type" :references []})))
              product (id-of db "Product")
              device (id-of db "Device")]
          (ok! db {:tag "RenameSchema" :id mass :name "TestMassRenamed"})
          (ok! db {:tag "SetDescription" :id mass :text "A test: mass"})
          (ok! db {:tag "SetUsageTips" :id mass :text "Only for tests"})
          (ok! db {:tag "UpsertItemTypeProperty" :id color
                   :property {:prop "Value" :json_type "string" :is_array false :required true}})
          (ok! db {:tag "UpsertItemTypeProperty" :id color
                   :property {:prop "Unit" :json_type "string" :is_array false :required false}})
          (doseq [c ["Red" "Blue"]]
            (ok! db {:tag "UpsertEnumOption" :id color
                     :option {:field "Value" :const c :title c :description ""}}))
          (ok! db {:tag "UpsertEnumOptionProp" :id color :field "Value" :const "Red"
                   :constraint {:prop "Unit" :pattern "^[A-Z]+$"}})
          (ok! db {:tag "UpsertEnumOptionProp" :id color :field "Value" :const "Blue"
                   :constraint {:prop "Unit" :pattern "^[a-z]+$"}})
          (ok! db {:tag "RemoveEnumOptionProp" :id color :field "Value" :const "Blue" :prop "Unit"})
          (ok! db {:tag "UpsertEnumOption" :id color
                   :option {:field "Value" :const "Green" :title "Green" :description "temporary"}})
          (ok! db {:tag "RemoveEnumOption" :id color :field "Value" :const "Green"})
          (ok! db {:tag "UpsertItemTypeProperty" :id color
                   :property {:prop "Decimals" :json_type "integer" :is_array false :required false}})
          (ok! db {:tag "RemoveItemTypeProperty" :id color :prop "Decimals"})
          (ok! db {:tag "AddReference" :parent product :relation "properties" :child mass})
          (ok! db {:tag "AddReference" :parent device :relation "properties" :child mass})
          (ok! db {:tag "RemoveReference" :parent device :relation "properties" :child mass})
          (ok! db {:tag "DeleteSchema" :id doomed})
          (let [text (export/export-yaml db)
                schemas (.. (import/parse text) -components -schemas)]
            (assert/equal (js-await (h/round-trip text)) text)
            (assert/deepEqual (aget schemas "TestMassRenamed")
                              (clj->js {:description "A test: mass"
                                        :allOf [{"$ref" "#/components/schemas/NumberItemType"}
                                                {"$ref" "#/components/schemas/MassUnitItemType"}]
                                        "x-ob-usage-tips" "Only for tests"}))
            (assert/deepEqual (aget schemas "TestColorItemType")
                              (clj->js {:description "" :type "object"
                                        :properties {:Unit {:type "string"} :Value {:type "string"}}
                                        :required ["Value"]
                                        :oneOf [{:properties {:Value {:const "Blue" :title "Blue" :description ""}}}
                                                {:properties {:Value {:const "Red" :title "Red" :description ""}
                                                              :Unit {:pattern "^[A-Z]+$"}}}]
                                        "x-ob-usage-tips" ""}))
            (assert/ok (some? (aget (members (.-Product schemas)) "TestMassRenamed")))
            (assert/ok (nil? (aget (members (.-Device schemas)) "TestMassRenamed")))
            (assert/ok (nil? (aget schemas "TestDoomedItemType"))))
          (undo-all! db)
          (assert/deepEqual (dump db) start)
          (.close db))))

(test "a rejected edit changes nothing and names what is wrong"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              start (dump db)
              string (id-of db "StringItemType")
              power (id-of db "PowerACMax")
              tries [[{:tag "RenameSchema" :id string :name "Text"} "fixed item types"]
                     [{:tag "DeleteSchema" :id string} "fixed item types"]
                     [{:tag "RenameSchema" :id power :name "Power AC"} "a name may use only"]
                     [{:tag "AddReference" :parent power :relation "allOf" :child string}
                      "PowerACMax composes 2 basic item types"]
                     [{:tag "RemoveReference" :parent power :relation "allOf" :child string}
                      "no such reference"]
                     [{:tag "CreateSchema" :name "Bare" :kind "element" :references []}
                      "Bare composes 0 basic item types"]]]
          (doseq [[e message] tries]
            (let [r (edit/apply! db e)]
              (assert/equal (:ok r) false (:tag e))
              (assert/ok (.includes (:error r) message) (str (:tag e) ": " (:error r)))))
          (assert/deepEqual (dump db) start)
          (assert/equal (.selectValue db "SELECT count(*) FROM edit_log") 0)
          (.close db))))

;; Random edits. Each step is an intent with random numbers, turned into a concrete edit
;; against the database as it is at that moment; edits the rules reject are skipped.

(def ^:private kinds ["element" "item_type" "object" "array"])
(def ^:private props ["Value" "Unit" "Decimals" "Precision" "StartTime" "EndTime"])
(def ^:private text (fc/oneof (fc/string #js {:maxLength 12}) (fc/constantFrom "" "a: b" "'q'")))

(def ^:private intent
  (fc/record #js {:op (fc/constantFrom "create" "rename" "delete" "describe" "tips" "add-ref"
                                       "remove-ref" "upsert-prop" "remove-prop" "upsert-option"
                                       "remove-option" "upsert-option-prop" "remove-option-prop")
                  :a (fc/nat) :b (fc/nat) :c (fc/nat)
                  :text text
                  :flag (fc/boolean)}))

(defn- pick [rows n] (when (seq rows) (nth rows (mod n (count rows)))))

(defn- realize
  "A concrete edit for an intent, or nil when the database offers nothing to apply it to"
  [conn {:keys [op a b c text flag]}]
  (let [ids (fn [where] (vec (.selectValues conn (str "SELECT id FROM schema " where " ORDER BY id"))))
        rows (fn [q] (vec (.selectObjects conn q)))]
    (case op
      "create" (let [kind (pick kinds a)
                     basic (pick (ids "WHERE name IN (SELECT name FROM fixed_item_type WHERE role = 'basic')") b)]
                 {:tag "CreateSchema" :name (str "New" a "x" b) :kind kind
                  :references (case kind
                                "element" [{:relation "allOf" :child basic}]
                                "array" (if-let [e (pick (ids "WHERE kind = 'element'") c)]
                                          [{:relation "items" :child e}] [])
                                [])})
      "rename" (when-let [id (pick (ids "") a)] {:tag "RenameSchema" :id id :name (str "Renamed" b)})
      "delete" (when-let [id (pick (ids "") a)] {:tag "DeleteSchema" :id id})
      "describe" (when-let [id (pick (ids "") a)] {:tag "SetDescription" :id id :text text})
      "tips" (when-let [id (pick (ids "") a)] {:tag "SetUsageTips" :id id :text text})
      "add-ref" (when-let [t (pick (rows "SELECT * FROM allowed_reference ORDER BY 1, 2, 3") a)]
                  (let [parent (pick (ids (str "WHERE kind = '" (:parent_kind t) "'")) b)
                        child (pick (ids (str "WHERE kind = '" (:child_kind t) "'")) c)]
                    (when (and parent child)
                      {:tag "AddReference" :parent parent :relation (:relation t) :child child})))
      "remove-ref" (when-let [r (pick (rows "SELECT * FROM schema_reference ORDER BY 1, 2, 3") a)]
                     {:tag "RemoveReference" :parent (:parent_id r) :relation (:relation r)
                      :child (:child_id r)})
      "upsert-prop" (when-let [id (pick (ids "WHERE kind = 'item_type'") a)]
                      {:tag "UpsertItemTypeProperty" :id id
                       :property {:prop (pick props b) :json_type (pick ["string" "number" "integer" "boolean"] c)
                                  :is_array flag :required (odd? c)
                                  :pattern (when (and (zero? (mod c 4)) (even? b)) "^[A-Z]*$")}})
      "remove-prop" (when-let [p (pick (rows "SELECT * FROM item_type_property ORDER BY 1, 2") a)]
                      {:tag "RemoveItemTypeProperty" :id (:item_type_id p) :prop (:prop p)})
      "upsert-option" (when-let [p (pick (rows "SELECT * FROM item_type_property
                                                WHERE prop IN ('Value', 'Unit') ORDER BY 1, 2") a)]
                        {:tag "UpsertEnumOption" :id (:item_type_id p)
                         :option {:field (:prop p)
                                  :const (case (:json_type p)
                                           "string" (str "C" (mod b 5))
                                           "boolean" flag
                                           (mod b 5))
                                  :title text :description ""}})
      "remove-option" (when-let [o (pick (rows "SELECT * FROM enum_option ORDER BY 1, 2, 3") a)]
                        {:tag "RemoveEnumOption" :id (:schema_id o) :field (:field o)
                         :const (js/JSON.parse (:const o))})
      "upsert-option-prop" (when-let [o (pick (rows "SELECT * FROM enum_option ORDER BY 1, 2, 3") a)]
                             {:tag "UpsertEnumOptionProp" :id (:schema_id o) :field (:field o)
                              :const (js/JSON.parse (:const o))
                              :constraint {:prop (if (= "Value" (:field o)) "Unit" "Value")
                                           :pattern (pick ["^[0-9]+$" "^.*$"] b)}})
      "remove-option-prop" (when-let [q (pick (rows "SELECT * FROM enum_option_prop ORDER BY 1, 2, 3, 4") a)]
                             {:tag "RemoveEnumOptionProp" :id (:schema_id q) :field (:field q)
                              :const (js/JSON.parse (:const q)) :prop (:prop q)}))))

(test "property: undoing every edit of a random sequence restores the start, and redoing restores the end"
      ^:async (fn []
        (js-await
         (fc/assert
          (fc/asyncProperty
           h/sample-doc (fc/array intent #js {:minLength 1 :maxLength 25})
           ^:async (fn [doc intents]
             (let [{:keys [db]} (js-await (import/import-yaml (yaml/dump doc export/yaml-options)))
                   start (dump db)]
               (doseq [i intents]
                 (when-let [e (realize db i)] (edit/apply! db e)))
               (let [end (dump db)
                     text (export/export-yaml db)]
                 (assert/equal (js-await (h/round-trip text)) text "the edited taxonomy round-trips")
                 (undo-all! db)
                 (assert/deepEqual (dump db) start "undo")
                 (redo-all! db)
                 (assert/deepEqual (dump db) end "redo"))
               (.close db))))
          (clj->js (h/fc-options 30))))))
