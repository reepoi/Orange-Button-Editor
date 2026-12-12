(ns taxonomy.helpers
  "Shared fixtures and generators for the tests."
  (:require ["node:fs" :as fs]
            ["node:path" :as path]
            ["node:url" :as url]
            ["fast-check$default" :as fc]
            [taxonomy.import :as import]
            [taxonomy.export :as export]))

(def master-path
  (path/resolve (path/dirname (url/fileURLToPath js/import.meta.url)) "../../../Master-OB-OpenAPI.yaml"))

(def master-text (fs/readFileSync master-path "utf8"))

(defn fc-options
  "fast-check settings: a fixed seed in CI, a fresh one when FC_SEED=random, and FC_RUNS cases."
  [runs]
  (let [env (.-env js/process)
        seed (.-FC_SEED env)]
    (cond-> {:numRuns (if (.-FC_RUNS env) (js/Number (.-FC_RUNS env)) runs)}
      (not= "random" seed) (assoc :seed (if seed (js/Number seed) 20261212)))))

(defn ^:async round-trip
  "export(import(text))"
  [text]
  (let [{:keys [db]} (js-await (import/import-yaml text))
        out (export/export-yaml db)]
    (.close db)
    out))

(defn refs-in
  "Every schema name a schema body refers to"
  [body]
  (let [found #js []]
    (letfn [(walk [v]
              (cond (array? v) (doseq [x v] (walk x))
                    (and (some? v) (= "object" (js/typeof v)))
                    (doseq [k (js/Object.keys v)]
                      (if (= "$ref" k)
                        (.push found (.replace (aget v k) "#/components/schemas/" ""))
                        (walk (aget v k))))))]
      (walk body))
    (vec found)))

(defn closure
  "The document holding only the named schemas and everything they refer to, so it is valid."
  [doc names]
  (let [schemas (.. doc -components -schemas)
        keep (js/Set.)]
    (letfn [(add [n] (when-not (.has keep n)
                       (.add keep n)
                       (doseq [r (refs-in (aget schemas n))] (add r))))]
      (doseq [n names] (add n)))
    (let [picked #js {}]
      (doseq [n (js/Object.keys schemas) :when (.has keep n)]
        (aset picked n (aget schemas n)))
      (js/Object.assign #js {} doc #js {:components #js {:schemas picked}}))))

(def sample-doc
  "A valid document from a few schemas of the real taxonomy and their dependencies"
  (let [doc (import/parse master-text)
        names (js/Object.keys (.. doc -components -schemas))]
    (.map (fc/subarray names #js {:minLength 1 :maxLength 4})
          (fn [picked] (closure doc picked)))))
