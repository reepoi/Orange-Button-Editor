(ns taxonomy.checks-test
  "Each hard rule against a small file that breaks it"
  (:require ["node:test" :refer [test]]
            ["node:assert/strict" :as assert]
            ["js-yaml$default" :as yaml]
            [taxonomy.import :as import]
            [taxonomy.export :as export]
            [taxonomy.checks :as checks]))

(defn- item-type [props & [enum-consts]]
  (cond-> {:description "" :type "object" :properties props}
    enum-consts (assoc :oneOf enum-consts)))

(defn- unit-enum-consts [& units]
  (mapv (fn [u] {:properties {:Unit {:const u :title u :description ""}}}) units))

(defn- ref [n] {"$ref" (str "#/components/schemas/" n)})

(def ^:private base
  {"StringItemType" (item-type {:Value {:type "string"}})
   "NumberItemType" (item-type {:Value {:type "number"}})
   "PowerItemType" (item-type {:Unit {:type "string"}} (unit-enum-consts "W" "kW" "MW"))
   "SmallPowerItemType" {:description ""
                         :allOf [(ref "PowerItemType")
                                 {:properties {:Unit {:type "string"}}
                                  :oneOf (unit-enum-consts "W" "kW")}]}
   "Power" {:description "" :allOf [(ref "NumberItemType") (ref "PowerItemType")]}})

(defn ^:async problems-of
  "The hard problems a full check finds in a file holding base plus extra schemas"
  [extra]
  (let [doc (clj->js {:openapi "3.2.1" :info {:version "0" :title "t"}
                      :components {:schemas (merge base extra)}})
        {:keys [db problems]} (js-await (import/import-yaml (yaml/dump doc export/yaml-options)))]
    (.close db)
    (mapv (fn [p] [(:rule p) (:name p)]) (checks/hard problems))))

(test "the base fixture is clean"
      ^:async (fn [] (assert/deepEqual (js-await (problems-of {})) [])))

(test "an element needs exactly one basic item type"
      ^:async (fn []
        (assert/deepEqual (js-await (problems-of {"Both" {:description ""
                                                           :allOf [(ref "NumberItemType") (ref "StringItemType")]}}))
                          ;; the two also disagree on Value's type
                          [["element_basic_item_type" "Both"] ["type_agreement" "Both"]])))

(test "a descendant may narrow its parent's enumeration but not add to it"
      ^:async (fn []
        (assert/deepEqual (js-await (problems-of {"BigPowerItemType"
                                                  {:description ""
                                                   :allOf [(ref "PowerItemType")
                                                           {:properties {:Unit {:type "string"}}
                                                            :oneOf (unit-enum-consts "MW" "GW")}]}}))
                          [["enum_compatible" "BigPowerItemType"]])))

(test "an item type declares a primitive or composes an item type"
      ^:async (fn []
        (assert/deepEqual (js-await (problems-of {"BareItemType" {:description "" :type "object"}}))
                          [["no_primitives" "BareItemType"]])))

(test "an item type declares the primitive it enumerates; a file that does not is a problem, and exports"
      ^:async (fn []
        (let [schemas (merge base {"TinyPowerItemType" {:description ""
                                                        :allOf [(ref "PowerItemType")
                                                                {:oneOf (unit-enum-consts "W")}]}})
              doc (clj->js {:openapi "3.2.1" :info {:version "0" :title "t"} :components {:schemas schemas}})
              {:keys [db problems]} (js-await (import/import-yaml (yaml/dump doc export/yaml-options)))
              text (export/export-yaml db)
              {again :db} (js-await (import/import-yaml text))]
          (assert/deepEqual (mapv (fn [p] [(:rule p) (:name p)]) (checks/hard problems))
                            [["enum_const_field" "TinyPowerItemType"]])
          (assert/equal (export/export-yaml again) text)
          (.close again)
          (.close db))))

(test "unrelated enumerations in one element must nest"
      ^:async (fn []
        (let [found (js-await (problems-of {"OtherPowerItemType" (item-type {:Unit {:type "string"}}
                                                                            (unit-enum-consts "W" "GW"))
                                            "Odd" {:description ""
                                                   :allOf [(ref "NumberItemType") (ref "SmallPowerItemType")
                                                           (ref "OtherPowerItemType")]}}))]
          (assert/ok (some #(= ["enum_compatible" "Odd"] %) found) (str found)))))

(test "a const must have its property's type and match its pattern"
      ^:async (fn []
        (assert/deepEqual (js-await (problems-of {"CodeItemType"
                                                  (item-type {:Value {:type "string" :pattern "^[A-Z]+$"}}
                                                             [{:properties {:Value {:const "abc" :title "" :description ""}}}
                                                              {:properties {:Value {:const 5 :title "" :description ""}}}])}))
                          [["const_value" "CodeItemType"] ["const_value" "CodeItemType"]])))

(test "item types in one lineage must agree on a primitive's type"
      ^:async (fn []
        (assert/deepEqual (js-await (problems-of {"TextPowerItemType"
                                                  {:description ""
                                                   :allOf [(ref "PowerItemType")
                                                           {:properties {:Unit {:type "number"}}}]}}))
                          ;; its inherited units are then not numbers either
                          [["type_agreement" "TextPowerItemType"]
                           ["const_value" "TextPowerItemType"] ["const_value" "TextPowerItemType"]
                           ["const_value" "TextPowerItemType"]])))

(test "an array field's enumeration constants cannot carry validators"
      ^:async (fn []
        (assert/deepEqual (js-await (problems-of {"SchemeItemType"
                                                  (item-type {:Unit {:type "array" :items {:type "string"}}
                                                              :Value {:type "string"}}
                                                             [{:properties {:Unit {:const "A" :title "" :description ""}
                                                                            :Value {:pattern "^[0-9]+$"}}}])}))
                          [["enum_const_field" "SchemeItemType"]])))

(test "a schema cannot compose itself"
      ^:async (fn []
        (assert/deepEqual (js-await (problems-of {"LoopItemType" {:description ""
                                                                  :allOf [(ref "LoopItemType")
                                                                          {:properties {:Value {:type "string"}}}]}}))
                          [["allof_cycle" "LoopItemType"]])))

(test "an enumeration constant must suit every schema that inherits it"
      ^:async (fn []
        (assert/deepEqual (js-await (problems-of {"DateItemType" (item-type {:Value {:type "string" :format "date"}})
                                                  "CodeItemType" (item-type {:Value {:type "string"}}
                                                                            [{:properties {:Value {:const "C0" :title "" :description ""}}}])
                                                  "WhenCode" {:description ""
                                                              :allOf [(ref "StringItemType") (ref "CodeItemType")
                                                                      (ref "DateItemType")]}}))
                          [["const_value" "WhenCode"]])))

(test "an item type enumerates one field in its oneOf"
      ^:async (fn []
        (assert/deepEqual (js-await (problems-of {"BothItemType"
                                                  (item-type {:Unit {:type "string"} :Value {:type "string"}}
                                                             [{:properties {:Unit {:const "A" :title "" :description ""}}}
                                                              {:properties {:Value {:const "B" :title "" :description ""}}}])}))
                          [["one_enumerated_field" "BothItemType"]])))

(test "names follow the taxonomy's validator: other characters are hard, lower camel case is soft"
      ^:async (fn []
        (let [doc (clj->js {:openapi "3.2.1" :info {:version "0" :title "t"}
                            :components {:schemas (merge base
                                                         {"Odd-Power" {:description "" :allOf [(ref "NumberItemType") (ref "PowerItemType")]}
                                                          "oddPower" {:description "" :allOf [(ref "NumberItemType") (ref "PowerItemType")]}
                                                          "ACPower2" {:description "" :allOf [(ref "NumberItemType") (ref "PowerItemType")]}})}})
              {:keys [db problems]} (js-await (import/import-yaml (yaml/dump doc export/yaml-options)))
              named (fn [rule] (vec (sort (for [p problems :when (= rule (:rule p))] [(:severity p) (:name p)]))))]
          (.close db)
          (assert/deepEqual (named "name_characters") [["hard" "Odd-Power"]])
          (assert/deepEqual (named "name_case") [["soft" "Odd-Power"] ["soft" "oddPower"]]))))

(test "StartTime and EndTime are date-times"
      ^:async (fn []
        (let [time {:type "string" :format "date-time"}]
          (assert/deepEqual (js-await (problems-of {"PeriodItemType" (item-type {:StartTime time :EndTime time})})) [])
          (doseq [bad [{:type "string"} {:type "string" :format "date"} {:type "string" :pattern "^[0-9]+$"}
                       {:type "integer"} {:type "array" :items time}]]
            (assert/deepEqual (js-await (problems-of {"PeriodItemType" (item-type {:StartTime bad :EndTime time})}))
                              [["time_format" "PeriodItemType"]] (js/JSON.stringify bad))
            (assert/deepEqual (js-await (problems-of {"PeriodItemType" (item-type {:EndTime bad})}))
                              [["time_format" "PeriodItemType"]] (js/JSON.stringify bad))))))
