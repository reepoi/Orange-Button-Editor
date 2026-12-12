(ns roundtrip
  "node out/roundtrip.mjs IN.yaml [OUT.yaml]: imports a taxonomy file, lists its problems,
  and writes the export (by default next to the input as IN.canonical.yaml). Exits 1 when the
  export of the export differs from the export, or when a hard rule is broken."
  (:require ["node:fs" :as fs]
            [taxonomy.import :as import]
            [taxonomy.export :as export]
            [taxonomy.checks :as checks]))

(defn ^:async main [in out]
  (let [t0 (js/performance.now)
        {:keys [db problems]} (js-await (import/import-yaml (fs/readFileSync in "utf8")))
        t1 (js/performance.now)
        text (export/export-yaml db)
        t2 (js/performance.now)
        again (export/export-yaml (:db (js-await (import/import-yaml text))))
        hard (checks/hard problems)]
    (fs/writeFileSync out text)
    (println (str "import " (.toFixed (- t1 t0) 0) " ms, export " (.toFixed (- t2 t1) 0) " ms; wrote " out))
    (doseq [[rule ps] (group-by :rule problems)]
      (println (str "  " rule " (" (:severity (first ps)) "): " (count ps) " — "
                    (.join (mapv #(str (:name %) " " (:detail %)) (take 3 ps)) "; "))))
    (println (str "unmodelled rows: " (:n (first (.selectObjects db "SELECT count(*) AS n FROM unmodelled")))))
    (println (if (= again text) "export is a fixed point: import + export reproduces it byte for byte"
                 "EXPORT IS NOT STABLE: exporting the export changes it"))
    (when (or (not= again text) (seq hard)) (set! (.-exitCode js/process) 1))))

(let [[in out] (.slice js/process.argv 2)]
  (main in (or out (.replace in #"\.ya?ml$" ".canonical.yaml"))))
