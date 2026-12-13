(ns taxonomy.fixtures-test
  "The shared fixtures of encoded edits (test/fixtures/edits.json) apply in order to the
  taxonomy, and undoing them all gives the file back. The Elm tests check that the app's
  encoder produces exactly these edits."
  (:require ["node:test" :refer [test]]
            ["node:assert/strict" :as assert]
            ["node:fs" :as fs]
            [taxonomy.helpers :as h]
            [taxonomy.import :as import]
            [taxonomy.export :as export]
            [taxonomy.edit :as edit]))

(def fixtures
  (js/JSON.parse (fs/readFileSync (js/URL. "../../test/fixtures/edits.json" (.-url js/import.meta)) "utf8")))

(test "every shared edit fixture applies, and undoing them all restores the file"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))]
          (doseq [f fixtures]
            (let [r (edit/apply! db (:edit f))]
              (assert/ok (:ok r) (str (:name f) ": " (:error r)))))
          (while (some? (edit/undo! db)))
          (assert/equal (export/export-yaml db) h/master-text)
          (.close db))))
