(ns taxonomy.roundtrip-test
  (:require ["node:test" :refer [test]]
            ["node:assert/strict" :as assert]
            ["fast-check$default" :as fc]
            ["js-yaml$default" :as yaml]
            [taxonomy.helpers :as h]
            [taxonomy.import :as import]
            [taxonomy.export :as export]
            [taxonomy.checks :as checks]))

(test "the master file imports with no hard problems"
      ^:async (fn []
        (let [{:keys [db problems]} (js-await (import/import-yaml h/master-text))]
          (assert/deepEqual (checks/hard problems) [])
          (assert/equal (.selectValue db "SELECT count(*) FROM schema") 1163)
          (.close db))))

(test "the master file is canonical: importing and exporting it gives the same bytes"
      ^:async (fn []
        (assert/equal (js-await (h/round-trip h/master-text)) h/master-text
                      (str "Master-OB-OpenAPI.yaml is not in the canonical format; "
                           "rewrite it with npm run roundtrip -- Master-OB-OpenAPI.yaml Master-OB-OpenAPI.yaml"))))

(test "the export keeps every schema and reference of the file it imports"
      ^:async (fn []
        (let [before (.. (import/parse h/master-text) -components -schemas)
              after (.. (import/parse (js-await (h/round-trip h/master-text))) -components -schemas)]
          (assert/deepEqual (js/Object.keys after) (js/Object.keys before))
          (doseq [n (js/Object.keys before)]
            (assert/deepEqual (sort (h/refs-in (aget after n))) (sort (h/refs-in (aget before n))) n)))))

(defn- own-part
  "Where a schema keeps its metadata: the top level, in both forms"
  [body]
  body)

(test "deprecated: true stays beside the description for every kind, and deprecated: false is left out"
      ^:async (fn []
        (let [doc (import/parse h/master-text)
              schemas (.. doc -components -schemas)
              set! (fn [name part value] (aset (part (aget schemas name)) "deprecated" value))
              deprecated ["AccountRole" "Device" "Devices" "MassItemType" "StringItemType"]]
          ;; an element, an object, an array, an item type that composes another, and one that
          ;; does not; false on an element and on an object
          (doseq [n deprecated] (set! n own-part true))
          (set! "Mass" own-part false)
          (set! "Site" own-part false)
          (let [{:keys [db]} (js-await (import/import-yaml (yaml/dump doc)))
                out (export/export-yaml db)
                exported (.. (import/parse out) -components -schemas)]
            (assert/deepEqual (vec (.selectValues db "SELECT name FROM schema WHERE deprecated = 1 ORDER BY name"))
                              deprecated)
            (doseq [n deprecated]
              (let [part (own-part (aget exported n))]
                (assert/equal (aget part "deprecated") true n)
                ;; right after the description
                (let [ks (js/Object.keys part)]
                  (assert/equal (aget ks (inc (.indexOf ks "description"))) "deprecated" n))))
            (assert/equal (.-length (or (.match out (js/RegExp. "deprecated: true" "g")) #js [])) 5)
            (assert/equal (.-length (or (.match out (js/RegExp. "deprecated: false" "g")) #js [])) 0)
            (assert/equal (js-await (h/round-trip out)) out)
            (.close db)))))

(test "property: export(import(x)) = x for canonical files sampled from the taxonomy"
      ^:async (fn []
        (js-await
         (fc/assert
          (fc/asyncProperty
           h/sample-doc
           ^:async (fn [doc]
             (let [x (js-await (h/round-trip (yaml/dump doc export/yaml-options)))]
               (assert/equal (js-await (h/round-trip x)) x))))
          (clj->js (h/fc-options 30))))))

(defn- shuffled [rng xs]
  (let [a (.slice xs)]
    (doseq [i (range (dec (count a)) 0 -1)]
      (let [j (rng (inc i)) t (aget a i)]
        (aset a i (aget a j))
        (aset a j t)))
    a))

(defn- shuffle-deep
  "The same data with every object's keys and every list reordered, except where order means
  something: an element's allOf is put back in a rule-defined order by export anyway."
  [rng v]
  (cond (array? v) (shuffled rng (.map v #(shuffle-deep rng %)))
        (and (some? v) (= "object" (js/typeof v)))
        (let [o #js {}]
          (doseq [k (shuffled rng (js/Object.keys v))]
            (aset o k (shuffle-deep rng (aget v k))))
          o)
        :else v))

(test "property: the export does not depend on the order of anything in the file"
      ^:async (fn []
        (js-await
         (fc/assert
          (fc/asyncProperty
           h/sample-doc (fc/infiniteStream (fc/nat))
           ^:async (fn [doc stream]
             (let [rng (fn [n] (mod (.-value (.next stream)) n))
                   canonical (js-await (h/round-trip (yaml/dump doc export/yaml-options)))
                   messy (yaml/dump (shuffle-deep rng (import/parse canonical)) export/yaml-options)]
               (assert/equal (js-await (h/round-trip messy)) canonical))))
          (clj->js (h/fc-options 30))))))

(def ^:private awkward-text
  "Text that YAML must quote or escape: quotes, colons, #, leading spaces, newlines, numbers"
  (fc/oneof (fc/string #js {:unit "grapheme"})
            (fc/constantFrom "" " leading" "trailing " "a: b" "# not a comment" "'quoted'"
                             "\"double\"" "line\nbreak" "050" "true" "null" "1.5" "- item"
                             "{x}" "multi\n\nparagraph\n" "tab\there" "\\backslash")))

(test "property: any description, usage tip or enumeration constant text survives the round trip"
      ^:async (fn []
        (js-await
         (fc/assert
          (fc/asyncProperty
           h/sample-doc awkward-text awkward-text awkward-text
           ^:async (fn [doc desc tips title]
             (let [{:keys [db]} (js-await (import/import-yaml (yaml/dump doc export/yaml-options)))]
               (.exec db #js {:sql "UPDATE schema SET description = ?, usage_tips = ?" :bind #js [desc tips]})
               (.exec db #js {:sql "UPDATE enum_const SET title = ?" :bind #js [title]})
               (let [x (export/export-yaml db)
                     {db2 :db} (js-await (import/import-yaml x))]
                 (assert/deepEqual (.selectValues db2 "SELECT DISTINCT description FROM schema") #js [desc])
                 (assert/deepEqual (.selectValues db2 "SELECT DISTINCT usage_tips FROM schema") #js [tips])
                 (when (pos? (.selectValue db2 "SELECT count(*) FROM enum_const"))
                   (assert/deepEqual (.selectValues db2 "SELECT DISTINCT title FROM enum_const") #js [title]))
                 (assert/equal (export/export-yaml db2) x)
                 (.close db) (.close db2)))))
          (clj->js (h/fc-options 30))))))

(defn- with-extra-keys
  "A copy of a document with keys the editor does not model in every object that has a shape:
  not in the maps whose keys are names, nor in paths and servers, which are kept whole"
  [doc]
  (letfn [(walk [v key]
            (cond (array? v) (.map v (fn [x] (walk x nil)))
                  (and (some? v) (= "object" (js/typeof v)))
                  (let [o #js {}
                        names? (contains? #{"schemas" "properties"} key)]
                    (doseq [k (js/Object.keys v)]
                      (aset o k (if (contains? #{"paths" "servers"} k) (aget v k)
                                    ;; a schema or primitive is a shape, whatever its name
                                    (walk (aget v k) (when-not names? k)))))
                    (when-not names?
                      (aset o "x-note" #js {:type "string" "$ref" "#/nowhere"})
                      (aset o "minLength" 3))
                    o)
                  :else v))]
    (walk doc nil)))

(test "keys the editor does not model are dropped on import, wherever they are, and change nothing else"
      ^:async (fn []
        (let [doc (with-extra-keys (import/parse h/master-text))
              {:keys [db problems]} (js-await (import/import-yaml (yaml/dump doc)))]
          (assert/deepEqual (checks/hard problems) [])
          (assert/equal (export/export-yaml db) h/master-text)
          (.close db)
          ;; the core form too, and another section of components
          (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
                core (with-extra-keys (export/document db))]
            (aset (.-components core) "parameters" #js {:P #js {:name "p" :in "query"}})
            (assert/equal (js-await (h/round-trip (yaml/dump core))) h/master-text)
            (.close db)))))

(test "a constant's requirement in keys the editor does not model is dropped, and the constant stays"
      ^:async (fn []
        (let [doc (fn [requirement]
                    (yaml/dump (clj->js {:openapi "3.2.1" :info {:version "0" :title "t"}
                                         :components
                                         {:schemas
                                          {:CodeItemType
                                           {:description "" :type "object"
                                            :properties {:Unit {:type "string"} :Value {:type "string"}}
                                            :required ["Value"]
                                            :oneOf [{:properties (merge {:Unit {:const "A" :title "A" :description ""}}
                                                                        requirement)}]
                                            "x-ob-usage-tips" ""}}}})
                               export/yaml-options))]
          (assert/equal (js-await (h/round-trip (doc {:Value {:minLength 3}}))) (doc {})))))

(defn- ^:async refused
  "Checks that the text is not imported, for the reason given"
  [text why]
  (js-await (assert/rejects (import/import-yaml text) (fn [e] (assert/match (.-message e) why) true))))

(test "an object's member that is not named as the schema it refers to is refused, not renamed"
      ^:async (fn []
        (let [doc (import/parse h/master-text)
              members (.. doc -components -schemas -Device -properties)
              [n] (js/Object.keys members)]
          (aset members "Foo" (aget members n))
          (js-delete members n)
          (js-await (refused (yaml/dump doc export/yaml-options)
                             (js/RegExp. (str "Device \\(member_name: Foo refers to " n)))))))

(test "a file that holds no taxonomy is refused"
      ^:async (fn []
        (doseq [text ["" "just text" "- a\n- b\n" "services:\n  db:\n    image: postgres\n" "components: {}\n"
                      "components:\n  schemas:\n" "components:\n  schemas: []\n"]]
          (js-await (refused text #"no components\.schemas")))
        ;; one with no schemas yet is a taxonomy
        (.close (:db (js-await (import/import-yaml "components:\n  schemas: {}\n"))))))
