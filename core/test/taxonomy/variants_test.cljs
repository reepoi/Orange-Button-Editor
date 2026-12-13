(ns taxonomy.variants-test
  "An object's variants (oneOf or anyOf beside its allOf), and switching an array's or an
  object's relation in one edit"
  (:require ["node:test" :refer [test]]
            ["node:assert/strict" :as assert]
            ["js-yaml$default" :as yaml]
            [taxonomy.helpers :as h]
            [taxonomy.import :as import]
            [taxonomy.export :as export]
            [taxonomy.edit :as edit]
            [taxonomy.example :as example]
            [taxonomy.model :as model]
            [taxonomy.resolve :as resolve]
            [taxonomy.example-test :refer [validator]]))

(defn- setup [db]
  (let [id #(.selectValue db "SELECT id FROM schema WHERE name = ?" #js [%])]
    {:id id
     :ok! (fn [e] (let [r (edit/apply! db e)] (assert/ok (:ok r) (:error r)) r))
     :refused (fn [e] (let [r (edit/apply! db e)] (assert/ok (not (:ok r)) (js/JSON.stringify (clj->js e))) (:error r)))}))

(defn- body [db name] (aget (.. (import/parse (export/export-yaml db)) -components -schemas) name))

(test "an object's variants are written beside its allOf, and read back the same"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              {:keys [id ok!]} (setup db)]
          (ok! {:tag "AddReference" :parent (id "Project") :relation "anyOf" :child (id "Site")})
          (ok! {:tag "AddReference" :parent (id "Project") :relation "anyOf" :child (id "Location")})
          (let [b (body db "Project")
                text (export/export-yaml db)]
            (assert/deepEqual (js/Object.keys b) ["allOf" "anyOf"])
            (assert/deepEqual (.-anyOf b) [{"$ref" "#/components/schemas/Location"}
                                                     {"$ref" "#/components/schemas/Site"}])
            ;; read back: the same references, none of it unmodelled, the same text again
            (let [{db2 :db problems :problems} (js-await (import/import-yaml text))]
              (assert/deepEqual (filterv #(= "hard" (:severity %)) problems) [])
              (assert/equal (.selectValue db2 "SELECT count(*) FROM unmodelled u JOIN schema s ON s.id = u.schema_id
                                               WHERE s.name = 'Project'") 0)
              (assert/deepEqual (vec (.selectValues db2 "SELECT c.name FROM schema_reference r
                                                         JOIN schema p ON p.id = r.parent_id JOIN schema c ON c.id = r.child_id
                                                         WHERE p.name = 'Project' AND r.relation = 'anyOf' ORDER BY c.name"))
                                ["Location" "Site"])
              (assert/equal (export/export-yaml db2) text)
              (.close db2)))
          (.close db))))

(test "variants are objects, of one relation, and never lead back to the object"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              {:keys [id ok! refused]} (setup db)]
          (assert/match (refused {:tag "AddReference" :parent (id "Project") :relation "oneOf" :child (id "SiteName")})
                        #"reference not allowed between these kinds")
          (ok! {:tag "AddReference" :parent (id "Project") :relation "oneOf" :child (id "Site")})
          (assert/match (refused {:tag "AddReference" :parent (id "Project") :relation "anyOf" :child (id "Location")})
                        #"Project has both oneOf and anyOf variants")
          ;; DeviceModule inherits from Device: Device would check a value against itself again
          (assert/match (refused {:tag "AddReference" :parent (id "Device") :relation "anyOf" :child (id "DeviceModule")})
                        #"Device is reached again from its variant DeviceModule")
          (assert/match (refused {:tag "AddReference" :parent (id "Project") :relation "oneOf" :child (id "Project")})
                        #"Project is reached again from its variant Project")
          ;; and when the allOf that closes the loop comes last
          (ok! {:tag "CreateSchema" :name "TestBase" :kind "object" :references []})
          (ok! {:tag "CreateSchema" :name "TestLeaf" :kind "object" :references []})
          (ok! {:tag "CreateSchema" :name "TestMiddle" :kind "object" :references [{:relation "allOf" :child (id "TestBase")}]})
          (ok! {:tag "AddReference" :parent (id "TestBase") :relation "oneOf" :child (id "TestLeaf")})
          (assert/match (refused {:tag "AddReference" :parent (id "TestLeaf") :relation "allOf" :child (id "TestMiddle")})
                        #"TestBase is reached again from its variant TestLeaf")
          (.close db))))

(test "an array's items change from one schema to any of several in one edit, which undoes in one step"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              {:keys [id ok! refused]} (setup db)
              before (export/export-yaml db)]
          ;; one step at a time, the rules refuse it
          (refused {:tag "AddReference" :parent (id "Devices") :relation "anyOf" :child (id "DeviceModule")})
          (refused {:tag "RemoveReference" :parent (id "Devices") :relation "items" :child (id "Device")})
          (let [r (ok! {:tag "SetRelation" :parent (id "Devices") :from "items" :to "anyOf"})]
            (assert/deepEqual (:inverse r) {"tag" "SetRelation" "parent" (id "Devices") "from" "anyOf" "to" "items"}))
          (ok! {:tag "AddReference" :parent (id "Devices") :relation "anyOf" :child (id "DeviceModule")})
          (ok! {:tag "AddReference" :parent (id "Devices") :relation "anyOf" :child (id "DeviceBattery")})
          (ok! {:tag "RemoveReference" :parent (id "Devices") :relation "anyOf" :child (id "Device")})
          (assert/deepEqual (.-items (aget (.-allOf (body db "Devices")) 0))
                            {"anyOf" [{"$ref" "#/components/schemas/DeviceBattery"}
                                      {"$ref" "#/components/schemas/DeviceModule"}]})
          ;; one schema again only with one reference
          (assert/match (refused {:tag "SetRelation" :parent (id "Devices") :from "anyOf" :to "items"})
                        #"Devices needs one items reference")
          (assert/match (refused {:tag "SetRelation" :parent (id "Devices") :from "oneOf" :to "allOf"})
                        #"no oneOf references")
          (dotimes [_ 4] (assert/ok (:ok (edit/undo! db))))
          (assert/equal (export/export-yaml db) before)
          (.close db))))

(test "an object's variants are resolved under its anyOf, inherited ones too, and its examples are one of them"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              {:keys [id ok!]} (setup db)]
          (ok! {:tag "CreateSchema" :name "TestPart" :kind "object" :references []})
          (ok! {:tag "CreateSchema" :name "TestWheel" :kind "object" :references []})
          (ok! {:tag "CreateSchema" :name "TestPedal" :kind "object" :references []})
          (ok! {:tag "AddReference" :parent (id "TestPart") :relation "properties" :child (id "SerialNum")})
          (ok! {:tag "AddReference" :parent (id "TestWheel") :relation "properties" :child (id "Width")})
          (ok! {:tag "AddReference" :parent (id "TestPedal") :relation "properties" :child (id "Length")})
          (ok! {:tag "AddReference" :parent (id "TestPart") :relation "anyOf" :child (id "TestWheel")})
          (ok! {:tag "AddReference" :parent (id "TestPart") :relation "anyOf" :child (id "TestPedal")})
          (ok! {:tag "CreateSchema" :name "TestFrontPart" :kind "object" :references [{:relation "allOf" :child (id "TestPart")}]})
          (let [mdl (model/model db)
                {:keys [data yaml]} (resolve/resolved-in mdl "TestPart" nil)
                lines (.split yaml "\n")]
            (assert/deepEqual (js/Object.keys data) ["type" "properties" "anyOf"])
            (assert/deepEqual (mapv #(js/Object.keys (.-properties %)) (.-anyOf data)) [["Length"] ["Width"]])
            (assert/deepEqual (filterv #(.startsWith (.trim %) "# Test") lines) ["  # TestPedal" "  # TestWheel"])
            ;; an object below one inheriting it has the same variants, said to come from it
            (assert/deepEqual (filterv #(.includes % "# Test")
                                       (.split (:yaml (resolve/resolved-in mdl "TestFrontPart" nil)) "\n"))
                              ["  # TestPedal; from TestPart" "  # TestWheel; from TestPart"])
            ;; examples: valid, each with the members of one variant
            (let [valid? (validator db)
                  seen (js/Set.)]
              (doseq [n ["TestPart" "TestFrontPart"] seed (range 40)]
                (let [v (:value (example/generate-in mdl n seed 2))]
                  (assert/equal (valid? n v) nil (js/JSON.stringify v))
                  (assert/ok (js/Object.hasOwn v "SerialNum"))
                  (assert/ok (not (and (js/Object.hasOwn v "Length") (js/Object.hasOwn v "Width"))))
                  (.add seen (if (js/Object.hasOwn v "Length") "Length" "Width"))))
              (assert/equal (.-size seen) 2)))
          ;; oneOf over objects warns: no value can match exactly one
          (let [r (ok! {:tag "SetRelation" :parent (id "TestPart") :from "anyOf" :to "oneOf"})]
            (assert/ok (some #(= "oneof_objects" (:rule %)) (:warnings r))))
          (.close db))))
