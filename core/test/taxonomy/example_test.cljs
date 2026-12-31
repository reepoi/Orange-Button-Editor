(ns taxonomy.example-test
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
            [taxonomy.model :as model]))

(defn validator
  "A function checking an instance against a named schema of the exported taxonomy, with
  formats checked; it returns ajv's errors, or nil when the instance is valid"
  [conn]
  (let [ajv (Ajv2020. #js {:strict false :allErrors true})
        doc (import/parse (export/export-yaml conn))]
    (add-formats ajv)
    (.addSchema ajv (js/Object.assign #js {"$id" "taxonomy"} doc))
    (fn [name value]
      (let [check (.getSchema ajv (str "taxonomy#/components/schemas/" name))]
        (when-not (check value) (.-errors check))))))

(defn- names [conn] (vec (.selectValues conn "SELECT name FROM schema ORDER BY name")))

(test "a full example of every schema in the taxonomy is valid"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              valid? (validator db)
              mdl (model/model db)]
          (doseq [n (names db)]
            (let [{:keys [value collapsed]} (example/generate-in mdl n 1 nil)]
              (assert/deepEqual collapsed [] n)
              (assert/equal (valid? n value) nil (str n ": " (js/JSON.stringify (valid? n value))))))
          (.close db))))

(test "identifiers follow their scheme, and a period ends after it starts"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              patterns {"DUNS" #"^[0-9]{9}$" "LEI" #"^[0-9A-Za-z]{20}$"
                        "UUID" #"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"}
              seen (js/Set.)
              mdl (model/model db)]
          (doseq [seed (range 300)]
            (let [v (:value (example/generate-in mdl "ProdID" seed 1))
                  r (get patterns (.-Unit v))]
              (.add seen (.-Unit v))
              (when r (assert/ok (.test r (.-Value v)) (js/JSON.stringify v)))))
          (assert/ok (every? #(.has seen %) ["DUNS" "LEI" "UUID"]))
          ;; no element composes TimeIntervalItemType yet, so make one
          (let [id #(.selectValue db "SELECT id FROM schema WHERE name = ?" #js [%])]
            (assert/ok (:ok (edit/apply! db {:tag "CreateSchema" :name "TestPeriodEnergy" :kind "element"
                                             :references (mapv (fn [n] {:relation "allOf" :child (id n)})
                                                               ["NumberItemType" "EnergyItemType"
                                                                "TimeIntervalItemType"])}))))
          (doseq [seed (range 50)
                  :let [mdl (model/model db)]]
            (let [v (:value (example/generate-in mdl "TestPeriodEnergy" seed nil))]
              (assert/ok (< (js/Date.parse (.-StartTime v)) (js/Date.parse (.-EndTime v))) (js/JSON.stringify v))))
          (.close db))))

(test "Decimals and Precision say how accurate the Value drawn is"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              mdl (model/model db)
              written (fn [x] (count (second (.split (str x) "."))))
              trailing (atom 0)]
          (doseq [seed (range 300)]
            ;; a number: Value to Decimals places is a whole number whose digits are Precision
            ;; (9 with Decimals 3 is 9000 thousandths: Precision 4)
            (let [v (:value (example/generate-in mdl "NumberItemType" seed nil))
                  value (.-Value v)
                  shifted (js/Math.round (* (js/Math.abs value) (js/Math.pow 10 (.-Decimals v))))]
              (assert/ok (<= (written value) (.-Decimals v)) (js/JSON.stringify v))
              (assert/equal (.-Precision v) (max 1 (count (.replace (str shifted) #"^0+" "")))
                            (js/JSON.stringify v))
              (when (< (written value) (.-Decimals v)) (swap! trailing inc)))
            ;; a list: Decimals is what its most accurate number has
            (let [v (:value (example/generate-in mdl "NumberArrayItemType" seed nil))]
              (assert/ok (every? #(<= (written %) (.-Decimals v)) (.-Value v)) (js/JSON.stringify v))))
          ;; some are like 9.000, whose zeros JSON does not write
          (assert/ok (pos? @trailing))
          (.close db))))

(defn- fill
  "The shallow example with each collapsed node replaced by the full example's value there"
  [shallow collapsed full]
  (let [at (fn [v path] (reduce (fn [x k] (aget x k)) v path))
        copy (js/structuredClone shallow)]
    (doseq [{:keys [path]} collapsed]
      (if (empty? path)
        (throw (js/Error. "root collapsed"))
        (aset (at copy (butlast path)) (last path) (at full path))))
    copy))

(test "property: opening fewer levels, or one node, shows the same values, and a seed always gives the same example"
      ^:async (fn []
        (let [{:keys [db]} (js-await (import/import-yaml h/master-text))
              objects (vec (.selectValues db "SELECT name FROM schema WHERE kind IN ('object', 'array') ORDER BY name"))
              mdl (model/model db)]
          (js-await
           (fc/assert
            (fc/property
             (fc/constantFrom.apply nil objects) (fc/integer) (fc/integer #js {:min 1 :max 4})
             (fn [name seed depth]
               (let [full (:value (example/generate-in mdl name seed nil))
                     {:keys [value collapsed]} (example/generate-in mdl name seed depth)]
                 (assert/deepEqual (fill value collapsed full) full)
                 (assert/deepEqual (:value (example/generate db name seed nil)) full)
                 ;; opening one closed node opens only that one, a level, with the full example's values
                 (when (seq collapsed)
                   (let [p (:path (first collapsed))
                         key (fn [c] (js/JSON.stringify (clj->js (mapv str (:path c)))))
                         r (example/generate-in mdl name seed depth [(mapv str p)])
                         now (set (map key (:collapsed r)))]
                     (assert/deepEqual (fill (:value r) (:collapsed r) full) full)
                     (assert/ok (not (contains? now (key (first collapsed)))))
                     (doseq [c (rest collapsed)] (assert/ok (contains? now (key c)) (key c)))))
                 ;; the assertions decide; fast-check takes a false result as a failure too
                 true)))
            (clj->js (h/fc-options 100))))
          (.close db))))

(test "property: examples are valid on taxonomies changed by random edits"
      ^:async (fn []
        (js-await
         (fc/assert
          (fc/asyncProperty
           h/sample-doc (fc/array h/intent #js {:maxLength 25}) (fc/integer)
           ^:async (fn [doc intents seed]
             (let [{:keys [db]} (js-await (import/import-yaml (yaml/dump doc export/yaml-options)))]
               (doseq [i intents]
                 (when-let [e (h/realize db i)] (edit/apply! db e)))
               (let [valid? (validator db)
                     mdl (model/model db)]
                 (doseq [n (names db)]
                   (let [v (:value (example/generate-in mdl n seed nil))]
                     (assert/equal (valid? n v) nil
                                   (str n " " (js/JSON.stringify v) ": " (js/JSON.stringify (valid? n v)))))))
               (.close db))))
          (clj->js (h/fc-options 30))))))

(test "an example of an opened file whose StartTime is not a date-time is still made"
      ^:async (fn []
        (doseq [format ["date" nil]]
          (let [doc (import/parse h/master-text)
                start (.. doc -components -schemas -TimeIntervalItemType -properties -StartTime)
                _ (if format (aset start "format" format) (js-delete start "format"))
                {:keys [db]} (js-await (import/import-yaml (yaml/dump doc export/yaml-options)))]
            (assert/equal (js/typeof (.-EndTime (:value (example/generate-in (model/model db) "TimeIntervalItemType" 1 nil)))) "string")
            (.close db)))))
