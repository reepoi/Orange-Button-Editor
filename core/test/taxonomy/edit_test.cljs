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
  ["schema" "schema_reference" "item_type_property" "enum_const" "enum_const_prop"
   "document_meta" "lineage"])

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
  "The members of an object schema in exported JSON, where sugar puts them beside its parents"
  [schema]
  (.-properties schema))

(defn- create-item-type!
  "A new item type that declares a string Value; its id"
  [conn name]
  (ok! conn {:tag "Compound"
             :edits [{:tag "CreateSchema" :name name :kind "item_type" :references []}
                     {:tag "UpsertItemTypeProperty" :id name
                      :property {:prop "Value" :json_type "string" :is_array false :required true}}]})
  (id-of conn name))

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
              color (create-item-type! db "TestColorItemType")
              doomed (create-item-type! db "TestDoomedItemType")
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
            (ok! db {:tag "UpsertEnumConst" :id color
                     :constant {:field "Value" :const c :title c :description ""}}))
          (ok! db {:tag "UpsertEnumConstProp" :id color :field "Value" :const "Red"
                   :constraint {:prop "Unit" :pattern "^[A-Z]+$"}})
          (ok! db {:tag "UpsertEnumConstProp" :id color :field "Value" :const "Blue"
                   :constraint {:prop "Unit" :pattern "^[a-z]+$"}})
          (ok! db {:tag "RemoveEnumConstProp" :id color :field "Value" :const "Blue" :prop "Unit"})
          (ok! db {:tag "UpsertEnumConst" :id color
                   :constant {:field "Value" :const "Green" :title "Green" :description "temporary"}})
          (ok! db {:tag "RemoveEnumConst" :id color :field "Value" :const "Green"})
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
              role (id-of db "AccountRole")
              ahj (id-of db "AHJLevelCodeItemType")
              ob-power (id-of db "OBElectricalPower")
              tries [[{:tag "RenameSchema" :id string :name "Text"} "fixed item types"]
                     [{:tag "DeleteSchema" :id string} "fixed item types"]
                     [{:tag "RenameSchema" :id power :name "Power AC"} "a name may use only"]
                     ;; the taxonomy's validator allows only 0-9, A-Z, a-z and _
                     [{:tag "RenameSchema" :id power :name "Power-AC"} "a name may use only"]
                     [{:tag "RenameSchema" :id power :name "Power.AC"} "a name may use only"]
                     [{:tag "AddReference" :parent power :relation "allOf" :child string}
                      "PowerACMax would compose 2 basic item types; an element composes exactly one"]
                     [{:tag "RemoveReference" :parent power :relation "allOf" :child string}
                      "no such reference"]
                     [{:tag "CreateSchema" :name "Bare" :kind "element" :references []}
                      "Bare would compose 0 basic item types"]
                     [{:tag "CreateSchema" :name "BareItemType" :kind "item_type" :references []}
                      "BareItemType would declare no primitives and compose no item type"]
                     [{:tag "RemoveItemTypeProperty" :id (id-of db "Receiver") :prop "Value"}
                      "Receiver would declare no primitives and compose no item type"]
                     ;; Unit is only inherited until the item type declares it too
                     [{:tag "Compound"
                       :edits [{:tag "CreateSchema" :name "SmallPowerItemType" :kind "item_type"
                                :references [{:relation "allOf" :child (id-of db "PowerItemType")}]}
                               {:tag "UpsertEnumConst" :id "SmallPowerItemType"
                                :constant {:field "Unit" :const "kW" :title "Kilowatt" :description ""}}]}
                      "SmallPowerItemType would have enumeration constants for Unit without declaring Unit itself"]
                     [{:tag "UpsertItemTypeProperty" :id string
                       :property {:prop "Value" :json_type "string" :is_array false :format nil
                                  :pattern "^[0-9" :unique_items false :required true}}
                      "not a valid regular expression"]
                     [{:tag "AddReference" :parent role :relation "allOf" :child ahj}
                      (str "AccountRole would compose both AHJLevelCodeItemType and AccountRoleItemType, "
                           "whose Value enumerations differ")]
                     [{:tag "UpsertEnumConst" :id ob-power
                       :constant {:field "Unit" :const "furlong" :title "Furlong" :description ""}}
                      (str "OBElectricalPower would offer Unit enumeration constant \"furlong\", which PowerItemType does not "
                           "offer: OBElectricalPower builds on PowerItemType, so it can only narrow its enumeration")]]]
          (doseq [[e message] tries]
            (let [r (edit/apply! db e)]
              (assert/equal (:ok r) false (:tag e))
              (assert/ok (.includes (:error r) message) (str (:tag e) ": " (:error r)))))
          (assert/deepEqual (dump db) start)
          (assert/equal (.selectValue db "SELECT count(*) FROM edit_log") 0)
          (.close db))))

(test "removing a primitive removes its enumeration constants and validation, and one undo brings them back"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              left (fn [table where]
                     (.selectValue db (str "SELECT count(*) FROM " table " q JOIN schema s ON s.id = q.schema_id WHERE " where)))
              unit {:prop "Unit" :json_type "string" :is_array false :required true}
              digits (fn [id] {:tag "UpsertEnumConstProp" :id id :field "Unit" :const "Digits"
                               :constraint {:prop "Value" :pattern "^[0-9]+$"}})
              add-unit! (fn [id]
                          (ok! db {:tag "UpsertItemTypeProperty" :id id :property unit})
                          (ok! db {:tag "UpsertEnumConst" :id id
                                   :constant {:field "Unit" :const "Digits" :title "Digits" :description ""}})
                          (ok! db (digits id)))
              code (create-item-type! db "TestCodeItemType")]
          (add-unit! code)
          (let [full (dump db)]
            ;; Unit goes with its constants and what they constrain
            (ok! db {:tag "RemoveItemTypeProperty" :id code :prop "Unit"})
            (assert/equal (left "enum_const" "s.name = 'TestCodeItemType'") 0)
            (assert/equal (left "enum_const_prop" "s.name = 'TestCodeItemType'") 0)
            (edit/undo! db)
            (assert/deepEqual (dump db) full)
            ;; Value goes with the constraints on it, and the constants of Unit stay
            (ok! db {:tag "RemoveItemTypeProperty" :id code :prop "Value"})
            (assert/equal (left "enum_const" "s.name = 'TestCodeItemType'") 1)
            (assert/equal (left "enum_const_prop" "s.name = 'TestCodeItemType'") 0)
            (edit/undo! db)
            (assert/deepEqual (dump db) full)
            ;; but a Value it also inherits is still there to constrain
            (ok! db {:tag "AddReference" :parent code :relation "allOf" :child (id-of db "StringItemType")})
            (ok! db {:tag "RemoveItemTypeProperty" :id code :prop "Value"})
            (assert/equal (left "enum_const_prop" "s.name = 'TestCodeItemType'") 1))
          (.close db))))

(test "property: undoing every edit of a random sequence restores the start, and redoing restores the end"
      ^:async (fn []
        (js-await
         (fc/assert
          (fc/asyncProperty
           h/sample-doc (fc/array h/intent #js {:minLength 1 :maxLength 25})
           ^:async (fn [doc intents]
             (let [{:keys [db]} (js-await (import/import-yaml (yaml/dump doc export/yaml-options)))
                   start (dump db)]
               (doseq [i intents]
                 (when-let [e (h/realize db i)] (edit/apply! db e)))
               (let [end (dump db)
                     text (export/export-yaml db)]
                 (assert/equal (js-await (h/round-trip text)) text "the edited taxonomy round-trips")
                 (undo-all! db)
                 (assert/deepEqual (dump db) start "undo")
                 (redo-all! db)
                 (assert/deepEqual (dump db) end "redo"))
               (.close db))))
          (clj->js (h/fc-options 30))))))

(test "undo and redo still work after a schema others made is taken in, where one of mine was deleted"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              mine {:tag "CreateSchema" :name "FooMine" :kind "object" :references []}
              before (dump db)]
          (ok! db mine)
          (ok! db {:tag "DeleteSchema" :id "FooMine"})
          (assert/ok (:ok (edit/apply-unlogged! db (assoc mine :name "BarTheirs"))))
          (undo-all! db)
          (assert/equal (id-of db "FooMine") js/undefined)
          ;; undone now, FooMine's place is still not another's
          (assert/ok (:ok (edit/apply-unlogged! db (assoc mine :name "BazTheirs"))))
          (redo-all! db)
          (undo-all! db)
          (doseq [n ["BarTheirs" "BazTheirs"]]
            (assert/ok (:ok (edit/apply-unlogged! db {:tag "DeleteSchema" :id n}))))
          (assert/deepEqual (dump db) before)
          (.close db))))
