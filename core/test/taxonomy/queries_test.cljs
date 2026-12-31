(ns taxonomy.queries-test
  "What the panels ask (taxonomy.queries), checked against the taxonomy read into maps"
  (:require ["node:test" :refer [test before after]]
            ["node:assert/strict" :as assert]
            [taxonomy.db :as db]
            [taxonomy.helpers :as h]
            [taxonomy.import :as import]
            [taxonomy.model :as model]
            [taxonomy.queries :as queries]))

(def state #js {})

(before ^:async (fn []
          (aset state "db" (:db (js-await (import/import-yaml h/master-text))))
          (aset state "model" (model/model (.-db state)))))

(after (fn [] (.close (.-db state))))

(defn- ask [query] (queries/run (.-db state) query))
(defn- names [rows] (mapv #(:name %) rows))
(defn- found
  "The names a search finds, all of them"
  [& filters]
  (names (ask {:tag "ListPage" :filters (vec filters) :after "" :limit 100000})))
(defn- schemas [pred] (vec (sort (map #(:name %) (filter pred (js/Array.from (.values (:schemas (.-model state)))))))))

(test "a search with no filter finds all but item types, and any kind finds them too"
      (fn []
        (assert/deepEqual (found) (schemas #(not= "item_type" (:kind %))))
        (assert/deepEqual (found {:tag "Kind" :kind "any"}) (schemas (fn [_] true)))
        (assert/deepEqual (found {:tag "Kind" :kind "item_type"}) (schemas #(= "item_type" (:kind %))))))

(test "filters narrow together"
      (fn []
        (assert/deepEqual (found {:tag "Kind" :kind "object"} {:tag "Undescribed"})
                          (schemas #(and (= "object" (:kind %)) (= "" (:description %)))))
        (assert/deepEqual (found {:tag "Named" :names ["Device" "ACInput"]}) ["ACInput" "Device"])
        (assert/deepEqual (found {:tag "Named" :names []}) [])))

(test "LIKE's own characters in a text are only themselves"
      (fn []
        (assert/deepEqual (found {:tag "Kind" :kind "any"} {:tag "Text" :text "_"})
                          (schemas #(or (.includes (:name %) "_") (.includes (:description %) "_"))))
        (assert/deepEqual (found {:tag "Kind" :kind "any"} {:tag "Text" :text "%"})
                          (schemas #(or (.includes (:name %) "%") (.includes (:description %) "%"))))))

(test "an object contains its members, inherited ones too, and they are contained in it"
      (fn []
        (let [members (vec (sort (map first (model/members (.-model state) "Device"))))]
          (assert/ok (seq members))
          (assert/deepEqual (vec (sort (names (ask {:tag "Members" :schema "Device"})))) members)
          (let [inside (set (found {:tag "In" :schema "Device"}))
                deep (set (found {:tag "InDeep" :schema "Device"}))]
            (doseq [m members]
              (assert/ok (contains? inside m) m)
              (assert/ok (contains? deep m) m))))))

(test "pages follow one another to the count"
      (fn []
        (let [filters [{:tag "Text" :text "power"}]
              pages (loop [after "" out []]
                      (let [page (names (ask {:tag "ListPage" :filters filters :after after :limit 7}))]
                        (if (seq page) (recur (last page) (into out page)) out)))]
          (assert/deepEqual pages (apply found filters))
          (assert/equal (:n (first (ask {:tag "ListCount" :filters filters}))) (count pages)))))

(test "suggestions page through every schema allowed, those starting with the text first"
      (fn []
        (let [ask-page (fn [later after]
                         (ask {:tag "Suggestions" :parentKind "object" :relation "properties" :schema "Device"
                               :text "de" :later later :after after :limit 9}))
              all (loop [later -1 after "" out []]
                    (let [page (vec (ask-page later after))]
                      (if (seq page) (recur (:later (last page)) (:name (last page)) (into out page)) out)))
              starts? #(.startsWith (.toLowerCase %) "de")]
          (assert/deepEqual (vec (sort (names all)))
                            (schemas #(and (not= "item_type" (:kind %)) (not= "Device" (:name %))
                                           (.includes (.toLowerCase (:name %)) "de"))))
          (assert/deepEqual (mapv #(= 0 (:later %)) all) (mapv #(starts? (:name %)) all)))))

(test "an unknown query or filter is an error"
      (fn []
        (assert/throws #(ask {:tag "Nope"}) #"Unknown query Nope")
        (assert/throws #(found {:tag "Nope"}) #"Unknown filter Nope")))

(test "the tables allow exactly the primitives there are, and they are listed in order"
      ^:async (fn []
        (let [conn (js-await (db/open-with-triggers))
              table (.selectValue conn "SELECT sql FROM sqlite_schema WHERE name = 'item_type_property'")
              [_ allowed] (.match table #"prop IN \(([^)]*)\)")]
          (assert/deepEqual (mapv #(.replaceAll % "'" "") (.split allowed #",\s*")) db/primitive-props)
          ;; declared in the opposite order
          (.exec conn "INSERT INTO schema (id, name, kind) VALUES (1, 'AllItemType', 'item_type')")
          (doseq [prop (reverse db/primitive-props)]
            (db/run! conn "INSERT INTO item_type_property (item_type_id, prop, json_type) VALUES (1, ?, 'string')" [prop]))
          (assert/deepEqual (mapv #(:prop %) (queries/run conn {:tag "Primitives" :schema "AllItemType"}))
                            db/primitive-props)
          (.close conn))))
