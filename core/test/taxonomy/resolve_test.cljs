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

(test "every schema's resolved definition reads back as its data, under its name: the comments are only comments"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              mdl (model/model db)]
          (doseq [n (names db)]
            (let [{:keys [data yaml]} (resolve/resolved-in mdl n 2)]
              (assert/deepEqual (yaml/load yaml) (js/JSON.parse (js/JSON.stringify (js-obj n data))) n)))
          (.close db))))

(defn- resolved-validator
  "Like the example tests' validator, against a taxonomy whose every schema is replaced by its
  resolved definition: what stays a $ref points at another resolved definition"
  [conn depth]
  (let [ajv (Ajv2020. #js {:strict false :allErrors true})
        doc (import/parse (export/export-yaml conn))
        mdl (model/model conn)
        schemas (.. doc -components -schemas)]
    (doseq [n (names conn)]
      (aset schemas n (:data (resolve/resolved-in mdl n depth))))
    (add-formats ajv)
    (.addSchema ajv (js/Object.assign #js {"$id" "resolved"} doc))
    (fn [name value]
      (let [check (.getSchema ajv (str "resolved#/components/schemas/" name))]
        (when-not (check value) (.-errors check))))))

(test "resolved definitions accept every schema's full example, and reject what the file rejects"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              mdl (model/model db)]
          (doseq [depth [1 2]
                  :let [valid? (resolved-validator db depth)]]
            (doseq [n (names db)]
              (let [v (:value (example/generate-in mdl n 1 nil))]
                (assert/equal (valid? n v) nil (str n " at depth " depth ": " (js/JSON.stringify (valid? n v))))))
            ;; an option the lineage does not offer, and a unit's pattern from an item type it composes
            (assert/notEqual (valid? "AccountRole" #js {:Value "NotARole"}) nil)
            (assert/notEqual (valid? "ProdID" #js {:Unit "LEI" :Value "too short"}) nil)
            (assert/equal (valid? "ProdID" #js {:Unit "LEI" :Value "ABCDEFGHIJ0123456789"}) nil))
          (.close db))))

(test "comments name where a part comes from, and only when it is not the schema's own"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              mdl (model/model db)
              text #(:yaml (resolve/resolved-in mdl % 2))]
          ;; an element: every primitive comes from an item type it composes
          (assert/deepEqual (comments (text "AccountRole"))
                            ["    Value:  # from AccountRoleItemType and StringItemType"
                             "  oneOf:  # Value options from AccountRoleItemType"])
          ;; an item type's own primitives and options carry no comment
          (assert/deepEqual (comments (text "MassItemType")) [])
          ;; inherited members name their parent; own members have no comment
          (let [t (text "EnergyACMeas")
                inherited (lines-with t "# from Measurement")
                parent-members (.selectValues db "SELECT c.name FROM schema_reference r JOIN schema p ON p.id = r.parent_id
                                                  JOIN schema c ON c.id = r.child_id
                                                  WHERE p.name = 'Measurement' AND r.relation = 'properties'")]
            (assert/equal (count inherited) (count parent-members))
            (doseq [m parent-members]
              (assert/ok (some #(.startsWith % (str "    " m ":  # from Measurement")) inherited) m)))
          ;; an array names its item, and what is below the depth says so
          (let [t (text "Devices")]
            (assert/ok (.startsWith t "Devices:\n  type: array\n  items:  # Device\n"))
            (assert/ok (.includes t "      Components:  # open level 3 to see it\n        $ref: '#/components/schemas/Components'\n"))
          ;; closed items: the $ref names them, so the comment only says how to see them
          (assert/ok (.includes (text "Job") (str "    AlternativeIdentifiers:\n      type: array\n      items:  # open level 3 to see it\n"
                                                  "        $ref: '#/components/schemas/AlternativeIdentifier'\n"))))
          (.close db))))

(test "opening one $ref below the depth resolves that one a level further, and keys and $refs carry links"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              mdl (model/model db)
              {:keys [yaml lines] :as r} (resolve/resolved-in mdl "Devices" 2 [["items" "properties" "Components"]])]
          ;; Components is open, and its item is closed a level further down
          (assert/ok (.includes yaml (str "      Components:\n        type: array\n        items:  # open level 4 to see it\n"
                                          "          $ref: '#/components/schemas/Component'\n")))
          ;; the others stay closed
          (assert/ok (.includes yaml "      Comments:  # open level 3 to see it\n"))
          (let [link-of (fn [start] (nth (first (filter #(.startsWith (first %) start) lines)) 2))]
            ;; a member's key drills into it as a member of its object
            (assert/deepEqual (link-of "      Components:") {:in "Device"})
            ;; a closed $ref opens at its path, which is what open takes
            (assert/deepEqual (link-of "          $ref: '#/components/schemas/Component'")
                              {:open ["items" "properties" "Components" "items"]})
            (assert/deepEqual (link-of "        $ref: '#/components/schemas/Comments'")
                              {:open ["items" "properties" "Comments"]})
            ;; keywords and primitives link nowhere
            (assert/equal (link-of "  type: array") nil)
            (assert/equal (link-of "          Value:") nil))
          (.close db))))

(test "an object inside itself stays a $ref; deprecated: true is kept and empty texts left out"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              id #(.selectValue db "SELECT id FROM schema WHERE name = ?" #js [%])
              ok! (fn [e] (let [r (edit/apply! db e)] (assert/ok (:ok r) (:error r))))]
          (ok! {:tag "CreateSchema" :name "TestNode" :kind "object" :references []})
          (ok! {:tag "CreateSchema" :name "TestNodes" :kind "array"
                :references [{:relation "items" :child (id "TestNode")}]})
          (ok! {:tag "AddReference" :parent (id "TestNode") :relation "properties" :child (id "TestNodes")})
          (ok! {:tag "SetDeprecated" :id (id "TestNode") :deprecated true})
          (let [{:keys [yaml closed]} (resolve/resolved-in (model/model db) "TestNode" nil)]
            (assert/equal yaml (str "TestNode:\n"
                                    "  deprecated: true\n"
                                    "  type: object\n"
                                    "  properties:\n"
                                    "    TestNodes:\n"
                                    "      type: array\n"
                                    "      items:  # TestNode is open above\n"
                                    "        $ref: '#/components/schemas/TestNode'\n"))
            (assert/equal closed 0))
          (assert/equal (resolve/resolved-yaml db "TestNodes")
                        (str "TestNodes:\n"
                             "  type: array\n"
                             "  items:  # TestNode\n"
                             "    deprecated: true\n"
                             "    type: object\n"
                             "    properties:\n"
                             "      TestNodes:  # TestNodes is open above\n"
                             "        $ref: '#/components/schemas/TestNodes'\n"))
          ;; a multi-line text, indented under its key, reads back whole
          (ok! {:tag "SetDescription" :id (id "TestNode") :text "Line one\nLine two"})
          (let [{:keys [yaml lines]} (resolve/resolved-in (model/model db) "TestNodes" nil)]
            (assert/equal (.. (yaml/load yaml) -TestNodes -items -description) "Line one\nLine two")
            (assert/deepEqual (mapv first (take 5 lines)) ["TestNodes:" "  type: array" "  items:" "    description: |-" "      Line one"])
            (assert/equal (second (nth lines 2)) "  # TestNode"))
          (.close db))))
