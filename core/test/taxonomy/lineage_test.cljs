(ns taxonomy.lineage-test
  (:require ["node:test" :refer [test]]
            ["node:assert/strict" :as assert]
            ["fast-check$default" :as fc]
            [taxonomy.helpers :as h]
            [taxonomy.db :as db]))

(def ^:private recomputed
  "lineage as a recursive query over the references: what the table must always equal"
  "WITH RECURSIVE up(id, ancestor_id) AS (
     SELECT id, id FROM schema
     UNION
     SELECT u.id, r.child_id FROM up u
     JOIN schema_reference r ON r.parent_id = u.ancestor_id AND r.relation = 'allOf'
     JOIN schema p ON p.id = r.parent_id AND p.kind <> 'array')
   SELECT id, ancestor_id FROM up ORDER BY 1, 2")

(def ^:private step
  "One change to a small graph of eight item types"
  (fc/oneof (fc/record #js {:op (fc/constant "add") :parent (fc/nat 7) :child (fc/nat 7)})
            (fc/record #js {:op (fc/constant "remove") :parent (fc/nat 7) :child (fc/nat 7)})
            (fc/record #js {:op (fc/constant "delete") :parent (fc/nat 7)})))

(test "property: after any sequence of reference changes and deletes, lineage equals its recomputation"
      ^:async (fn []
        (js-await
         (fc/assert
          (fc/asyncProperty
           (fc/array step #js {:maxLength 30})
           ^:async (fn [steps]
             (let [conn (js-await (db/open-with-triggers))]
               (doseq [i (range 8)]
                 (db/run! conn "INSERT INTO schema (id, name, kind) VALUES (?, ?, 'item_type')"
                          [i (str "T" i)]))
               (doseq [{:keys [op parent child]} steps]
                 (case op
                   "add" (when (not= parent child)  ; only between schemas not yet deleted
                           (db/run! conn (str "INSERT OR IGNORE INTO schema_reference "
                                              "SELECT ?1, ?2, 'allOf' "
                                              "WHERE (SELECT count(*) FROM schema WHERE id IN (?1, ?2)) = 2")
                                    [parent child]))
                   "remove" (db/run! conn "DELETE FROM schema_reference WHERE parent_id = ? AND child_id = ?"
                                     [parent child])
                   "delete" (db/run! conn "DELETE FROM schema WHERE id = ?" [parent])))
               (assert/deepEqual (.selectArrays conn "SELECT id, ancestor_id FROM lineage ORDER BY 1, 2")
                                 (.selectArrays conn recomputed))
               (.close conn))))
          (clj->js (h/fc-options 200))))))
