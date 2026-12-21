(ns taxonomy.sugar-test
  "Syntax sugar: desugar and sugar undo each other, and the two forms accept the same values."
  (:require ["node:test" :refer [test]]
            ["node:assert/strict" :as assert]
            ["fast-check$default" :as fc]
            ["js-yaml$default" :as yaml]
            ["ajv/dist/2020.js$default" :as Ajv2020]
            ["ajv-formats$default" :as add-formats]
            [taxonomy.helpers :as h]
            [taxonomy.import :as import]
            [taxonomy.export :as export]
            [taxonomy.edit :as edit]
            [taxonomy.example :as example]
            [taxonomy.model :as model]
            [taxonomy.sugar :as sugar]))

(defn- text [x] (js/JSON.stringify x))
(defn- schemas [doc] (.. doc -components -schemas))

(defn- check-pair!
  "desugar(sugar(c)) = c and sugar(desugar(s)) = s, key order included"
  [db]
  (let [core (import/parse (export/export-yaml db "core"))
        sugared (import/parse (export/export-yaml db))]
    (assert/equal (text (sugar/sugar core)) (text sugared))
    (assert/equal (text (sugar/desugar sugared)) (text core))
    (assert/equal (text (sugar/desugar core)) (text core) "desugar leaves the core form as it is")))

(test "the master file is sugared, and its core form is the inverse"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              sugared (schemas (import/parse h/master-text))
              core (schemas (import/parse (export/export-yaml db "core")))]
          (check-pair! db)
          ;; rule 1: no schema is a one-part allOf; rule 3: no item list of one; rule 4: no
          ;; top-level oneOf of one required primitive is left
          (doseq [n (js/Object.keys sugared)
                  :let [b (aget sugared n)]]
            (assert/ok (not (and (.-allOf b) (= 1 (count (.-allOf b))) (not (.-type b)))) n)
            (assert/ok (not (some-> b .-items .-allOf (.-length) (= 1))) n))
          (assert/equal (count (filter #(.-oneOf (aget sugared %)) (filter #(.endsWith % "ItemType") (js/Object.keys sugared))))
                        1 "only the item type whose enumeration constants constrain another primitive keeps a top-level oneOf")
          ;; the core form: metadata on top, items always a list
          (assert/deepEqual (js/Object.keys (aget core "ACOutputs")) ["description" "allOf" "x-ob-usage-tips"])
          (assert/deepEqual (.-items (aget (.-allOf (aget core "ACOutputs")) 0))
                            {"allOf" [{"$ref" "#/components/schemas/ACOutput"}]})
          (.close db))))

(test "property: sugar and desugar are inverses on any taxonomy the editor can make"
      ^:async (fn []
        (js-await
         (fc/assert
          (fc/asyncProperty
           h/sample-doc (fc/array h/intent #js {:maxLength 25})
           ^:async (fn [doc intents]
             (let [{:keys [db]} (js-await (import/import-yaml (yaml/dump doc export/yaml-options)))]
               (doseq [i intents]
                 (when-let [e (h/realize db i)] (edit/apply! db e)))
               (check-pair! db)
               (.close db))))
          (clj->js (h/fc-options 40))))))

;; The two forms accept the same values: every example of every schema, and every way of
;; breaking one by a step (a key left out, a value replaced), passes or fails both alike.

(defn- validator [doc]
  (let [ajv (Ajv2020. #js {:strict false :allErrors false})]
    (add-formats ajv)
    (.addSchema ajv (js/Object.assign #js {"$id" "taxonomy"} doc))
    (fn [name value] ((.getSchema ajv (str "taxonomy#/components/schemas/" name)) value))))

(defn- with [o k v] (let [c (js/Object.assign #js {} o)] (aset c k v) c))

(defn- broken
  "Values one step from v: each object key left out or replaced, each list entry replaced"
  [v]
  (let [odd ["zz" 7 nil true]]
    (cond
      (array? v) (concat (for [i (range (min 2 (count v))) o odd]
                           (let [c (.slice v)] (aset c i o) c))
                         (for [i (range (min 2 (count v))) b (broken (aget v i))]
                           (let [c (.slice v)] (aset c i b) c)))
      (and (some? v) (= "object" (js/typeof v)))
      (concat (for [k (js/Object.keys v)]
                (let [c (js/Object.assign #js {} v)] (js-delete c k) c))
              (for [k (js/Object.keys v) o odd]
                (with v k o))
              (for [k (js/Object.keys v) b (take 6 (broken (aget v k)))]
                (with v k b)))
      :else odd)))

(test "the sugared and core forms accept and refuse the same values for every schema"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              core? (validator (import/parse (export/export-yaml db "core")))
              sugared? (validator (import/parse (export/export-yaml db)))
              mdl (model/model db)
              refused (atom 0)]
          (doseq [n (vec (.selectValues db "SELECT name FROM schema ORDER BY name"))
                  seed [1 2]
                  :let [v (:value (example/generate-in mdl n seed 2))]
                  x (cons v (take 40 (broken v)))]
            (let [a (core? n x)]
              (when-not a (swap! refused inc))
              (assert/equal (sugared? n x) a (str n " " (text x)))))
          ;; the broken values do test something
          (assert/ok (> @refused 10000) (str @refused))
          (.close db))))

;; Each rule's condition, at its edge

(defn- doc-of [bodies]
  (clj->js {"openapi" "3.2.1" "components" {"schemas" bodies}}))

(defn- round [bodies]
  (let [core (doc-of bodies)]
    {:sugared (schemas (sugar/sugar core))
     :back (schemas (sugar/desugar (sugar/sugar core)))
     :core (schemas core)}))

(def ^:private unit-enum-consts
  [{"properties" {"Unit" {"const" "a" "title" "A" "description" ""}}}
   {"properties" {"Unit" {"const" "b" "title" "B" "description" ""}}}])

(test "an enumeration moves under its primitive only when the primitive is required and nothing else is constrained"
      (fn []
        (let [{:keys [sugared back core]}
              (round {"Required" {"type" "object" "properties" {"Unit" {"type" "string"}}
                                  "required" ["Unit"] "oneOf" unit-enum-consts}
                      "Optional" {"type" "object" "properties" {"Unit" {"type" "string"}}
                                  "oneOf" unit-enum-consts}
                      "Composed" {"allOf" [{"$ref" "#/components/schemas/Required"}
                                           {"properties" {"Unit" {"type" "string"}} "oneOf" unit-enum-consts}]}
                      "Crossed" {"type" "object" "properties" {"Unit" {"type" "string"} "Value" {"type" "string"}}
                                 "required" ["Unit"]
                                 "oneOf" [{"properties" {"Unit" {"const" "a" "title" "" "description" ""}
                                                         "Value" {"pattern" "^x$"}}}]}})]
          (assert/deepEqual (.. sugared -Required -properties -Unit -oneOf)
                            #js [#js {"const" "a" "title" "A" "description" ""}
                                 #js {"const" "b" "title" "B" "description" ""}])
          (assert/equal (.. sugared -Required -oneOf) js/undefined)
          ;; required in what it composes is enough
          (assert/ok (.. sugared -Composed -properties -Unit -oneOf))
          (assert/deepEqual (js/Object.keys (.-Composed sugared)) ["type" "allOf" "properties"])
          ;; a missing Unit passes the nested form and fails the top-level one, so it stays
          (assert/equal (text (.-Optional sugared)) (text (.-Optional core)))
          (assert/equal (text (.-Crossed sugared)) (text (.-Crossed core)))
          (assert/equal (text back) (text core)))))

(test "an allOf is merged only when nothing clashes, and a list of one stays unless it is allOf"
      (fn []
        (let [{:keys [sugared back core]}
              (round {"Clash" {"description" "d" "x-a" 1
                               "allOf" [{"type" "object" "properties" {} "x-a" 2}]}
                      "Variant" {"allOf" [{"type" "object" "properties" {}}]
                                 "oneOf" [{"$ref" "#/components/schemas/Clash"}]}
                      "One" {"allOf" [{"type" "array" "items" {"oneOf" [{"$ref" "#/components/schemas/Clash"}]}}]}
                      "Many" {"allOf" [{"type" "array" "items" {"allOf" [{"$ref" "#/components/schemas/Clash"}
                                                                          {"$ref" "#/components/schemas/Variant"}]}}]}
                      "Two" {"description" "" "allOf" [{"$ref" "#/components/schemas/A"} {"$ref" "#/components/schemas/B"}]}
                      "Lone" {"description" "" "allOf" [{"$ref" "#/components/schemas/A"}] "x-ob-usage-tips" ""}
                      "Empty" {"description" "" "allOf" [{"$ref" "#/components/schemas/Lone"} {}] "x-ob-usage-tips" ""}})]
          (assert/equal (text (.-Clash sugared)) (text (.-Clash core)))
          (assert/deepEqual (js/Object.keys (.-Variant sugared)) ["type" "properties" "oneOf"])
          (assert/deepEqual (.. sugared -One -items) #js {"oneOf" #js [#js {"$ref" "#/components/schemas/Clash"}]})
          (assert/equal (.. sugared -Many -items -allOf -length) 2)
          (assert/equal (text (.-Two sugared)) (text (.-Two core)))
          (assert/deepEqual (.-Lone sugared) #js {"description" "" "$ref" "#/components/schemas/A" "x-ob-usage-tips" ""})
          ;; an item type composing another with nothing of its own keeps type: object, so
          ;; it is not read as an element
          (assert/deepEqual (.-Empty sugared) #js {"description" "" "type" "object"
                                                   "allOf" #js [#js {"$ref" "#/components/schemas/Lone"}]
                                                   "x-ob-usage-tips" ""})
          (assert/equal (text back) (text core)))))
