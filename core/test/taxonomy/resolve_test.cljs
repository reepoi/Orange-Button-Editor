(ns taxonomy.resolve-test
  (:require ["node:test" :refer [test]]
            ["node:assert/strict" :as assert]
            ["js-yaml$default" :as yaml]
            ["ajv/dist/2020.js$default" :as Ajv2020]
            ["ajv-formats$default" :as add-formats]
            [taxonomy.helpers :as h]
            [taxonomy.import :as import]
            [taxonomy.export :as export]
            [taxonomy.edit :as edit]
            [taxonomy.example :as example]
            [taxonomy.model :as model]
            [taxonomy.resolve :as resolve]))

(defn- names [conn] (vec (.selectValues conn "SELECT name FROM schema ORDER BY name")))

(defn- lines-with [text s] (filterv #(.includes % s) (.split text "\n")))

(defn- comments [text] (lines-with text "  # "))

(test "every schema's definition, in either form, reads back as its data, under its name: the comments are only comments"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              mdl (model/model db)]
          (doseq [n (names db) form ["sugared" "core"]]
            (let [{:keys [data yaml]} (resolve/definition-in db mdl n form)]
              (assert/deepEqual (yaml/load yaml) (js/JSON.parse (js/JSON.stringify (js-obj n data))) (str n " " form))))
          (.close db))))

(defn- definition-validator
  "Like the example tests' validator, against a taxonomy whose every schema is replaced by its
  definition in the OpenAPI tab: what stays a $ref points at another such definition"
  [conn form]
  (let [ajv (Ajv2020. #js {:strict false :allErrors true})
        doc (import/parse (export/export-yaml conn))
        mdl (model/model conn)
        schemas (.. doc -components -schemas)]
    (doseq [n (names conn)]
      (aset schemas n (:data (resolve/definition-in conn mdl n form))))
    (add-formats ajv)
    (.addSchema ajv (js/Object.assign #js {"$id" "definitions"} doc))
    (fn [name value]
      (let [check (.getSchema ajv (str "definitions#/components/schemas/" name))]
        (when-not (check value) (.-errors check))))))

(test "definitions accept every schema's full example, and reject what the file rejects"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              mdl (model/model db)]
          (doseq [form ["sugared" "core"]
                  :let [valid? (definition-validator db form)]]
            (doseq [n (names db)]
              (let [v (:value (example/generate-in mdl n 1 nil))]
                (assert/equal (valid? n v) nil (str n " " form ": " (js/JSON.stringify (valid? n v))))))
            ;; an option the lineage does not offer, and a unit's pattern from an item type it composes
            (assert/notEqual (valid? "AccountRole" #js {:Value "NotARole"}) nil)
            (assert/notEqual (valid? "ProdID" #js {:Unit "LEI" :Value "too short"}) nil)
            (assert/equal (valid? "ProdID" #js {:Unit "LEI" :Value "ABCDEFGHIJ0123456789"}) nil)
            ;; a member resolved in place still checks its options
            (assert/notEqual (valid? "Account" #js {:AccountRole #js {:Value "NotARole"}}) nil))
          (.close db))))

(test "only $refs to elements are resolved; parents and other $refs stay as the file writes them"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              mdl (model/model db)
              text (fn [n form] (:yaml (resolve/definition-in db mdl n form)))]
          ;; an object as the file writes it: its parent a $ref, an array and an object member too
          (assert/equal (text "DeviceBattery" "sugared")
                        (str "DeviceBattery:\n"
                             "  description: A chemical electrical storage device\n"
                             "  type: object\n"
                             "  allOf:\n"
                             "  - $ref: '#/components/schemas/Device'\n"
                             "  properties:\n"
                             "    CryptographicKeyIDs:\n"
                             "      $ref: '#/components/schemas/CryptographicKeyIDs'\n"
                             "    Firmware:\n"
                             "      $ref: '#/components/schemas/Firmware'\n"
                             "  x-ob-usage-tips: ''\n"))
          ;; and in the core form
          (assert/ok (.startsWith (text "DeviceBattery" "core")
                                  (str "DeviceBattery:\n"
                                       "  description: A chemical electrical storage device\n"
                                       "  allOf:\n"
                                       "  - $ref: '#/components/schemas/Device'\n"
                                       "  - type: object\n")))
          ;; element members are resolved; their key is their name, so no comment says it
          (assert/ok (.includes (text "Address" "sugared")
                                (str "    AddrLine1:\n"
                                     "      description: First line of a mailing or physical address.\n"
                                     "      type: object\n"
                                     "      properties:\n"
                                     "        Value:  # from StringItemType\n"
                                     "          type: string\n"
                                     "      required:\n"
                                     "      - Value\n")))
          ;; an array of an element names it, where the name would be lost
          (assert/ok (.startsWith (text "AnswerOptions" "sugared")
                                  "AnswerOptions:\n  description: ''\n  type: array\n  items:  # AnswerOption\n"))
          (assert/ok (.includes (text "AnswerOptions" "core") "    items:\n      allOf:\n      # AnswerOption\n"))
          (.close db))))

(test "comments name where a part comes from, and options sit under their primitive in the sugared form"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              mdl (model/model db)
              text (fn [n form] (:yaml (resolve/definition-in db mdl n form)))]
          (assert/deepEqual (comments (text "AccountRole" "sugared"))
                            ["    Value:  # from AccountRoleItemType and StringItemType"
                             "      oneOf:  # options from AccountRoleItemType"])
          (assert/deepEqual (comments (text "AccountRole" "core"))
                            ["    Value:  # from AccountRoleItemType and StringItemType"
                             "  oneOf:  # Value options from AccountRoleItemType"])
          ;; options that constrain another primitive stay at the top in both forms
          (assert/ok (.includes (text "ProdID" "sugared") "  oneOf:  # Unit options from IdentifierTypeItemType\n"))
          ;; an item type is shown as the file writes it, so its own parts carry no comment
          (assert/deepEqual (comments (text "MassUnitItemType" "sugared")) [])
          (.close db))))

(test "a member's key drills into it, and a $ref goes to the schema it names"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              mdl (model/model db)
              link-of (fn [n form start]
                        (nth (first (filter #(.startsWith (first %) start) (:lines (resolve/definition-in db mdl n form)))) 2))]
          (assert/deepEqual (link-of "Address" "sugared" "    AddrLine1:") {:in "Address"})
          (assert/deepEqual (link-of "DeviceBattery" "core" "      Firmware:") {:in "DeviceBattery"})
          (assert/deepEqual (link-of "DeviceBattery" "sugared" "  - $ref: '#/components/schemas/Device'") {:ref "Device"})
          (assert/deepEqual (link-of "DeviceBattery" "sugared" "      $ref: '#/components/schemas/Firmware'") {:ref "Firmware"})
          ;; keywords and primitives link nowhere, nor do an item type's primitives
          (assert/equal (link-of "DeviceBattery" "sugared" "  type: object") nil)
          (assert/equal (link-of "Address" "sugared" "        Value:") nil)
          (assert/equal (link-of "MassUnitItemType" "sugared" "    Unit:") nil)
          (.close db))))

(test "an inlined element keeps deprecated: true and leaves out empty texts; a multi-line text reads back whole"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              id #(.selectValue db "SELECT id FROM schema WHERE name = ?" #js [%])
              ok! (fn [e] (let [r (edit/apply! db e)] (assert/ok (:ok r) (:error r))))]
          (ok! {:tag "CreateSchema" :name "TestThing" :kind "element"
                :references [{:relation "allOf" :child (id "StringItemType")}]})
          (ok! {:tag "CreateSchema" :name "TestThings" :kind "array"
                :references [{:relation "allOf" :child (id "TestThing")}]})
          (ok! {:tag "SetDeprecated" :id (id "TestThing") :deprecated true})
          (assert/equal (resolve/definition-yaml db "TestThings")
                        (str "TestThings:\n"
                             "  description: ''\n"
                             "  type: array\n"
                             "  items:  # TestThing\n"
                             "    deprecated: true\n"
                             "    type: object\n"
                             "    properties:\n"
                             "      Value:  # from StringItemType\n"
                             "        type: string\n"
                             "    required:\n"
                             "    - Value\n"
                             "  x-ob-usage-tips: ''\n"))
          (ok! {:tag "SetDescription" :id (id "TestThing") :text "Line one\nLine two"})
          (let [{:keys [yaml lines]} (resolve/definition-in db (model/model db) "TestThings" "sugared")]
            (assert/equal (.. (yaml/load yaml) -TestThings -items -description) "Line one\nLine two")
            (assert/deepEqual (mapv first (take 6 lines))
                              ["TestThings:" "  description: ''" "  type: array" "  items:" "    description: |-" "      Line one"])
            (assert/equal (second (nth lines 3)) "  # TestThing"))
          (.close db))))
