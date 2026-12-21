(ns taxonomy.changelog
  "A change log from diff edits (design doc, Diff, Change log): edits grouped into sentences,
  names sorted, such as \"Adds ProgramName and StartDateTime elements\" or \"Device: adds
  members A and B; removes C\".")

(defn- english-list
  "A, B and C"
  [names]
  (let [names (vec names)]
    (case (count names)
      0 ""
      1 (first names)
      (str (.join (vec (butlast names)) ", ") " and " (last names)))))

(def ^:private kind-words
  {"element" ["element" "elements"] "item_type" ["item type" "item types"]
   "object" ["object" "objects"] "array" ["array" "arrays"]})

(defn- counted [kind n] (get (get kind-words kind) (if (= 1 n) 0 1)))

(def ^:private relation-words
  "What a reference adds to its parent, by the parent's kind and the relation"
  {"element allOf" "item types" "item_type allOf" "item types" "object allOf" "parents"
   "object properties" "members" "array allOf" "items"
   "array oneOf" "items" "array anyOf" "items" "object oneOf" "variants" "object anyOf" "variants"})

(def ^:private singular
  {"members" "member" "parents" "parent" "items" "item" "variants" "variant" "item types" "item type"
   "units" "unit" "enumeration constants" "enumeration constant" "primitives" "primitive"
   "descriptions of" "the description of"})

(defn- const-text [c] (if (string? c) c (js/JSON.stringify c)))

(defn- clause
  "verb plus the sorted names, or nil when there are none"
  [verb noun names]
  (when (seq names)
    (let [names (sort (distinct names))
          ;; one name takes the singular: "adds member X", "removes unit Gt"
          noun (if (= 1 (count names)) (get singular noun noun) noun)]
      (str verb (when noun (str " " noun)) " " (english-list names)))))

(defn change-log
  "Sentences describing the edits. kind-of gives a schema's kind by name (for references,
  whose parents may exist in either file)."
  [edits kind-of]
  (let [by-tag (fn [& tags] (filter #(contains? (set tags) (:tag %)) edits))
        created (set (map #(:name %) (by-tag "CreateSchema")))
        ;; a schema deleted and created again changed kind: it is described as both
        new? (fn [n] (contains? created n))
        per-schema (js/Map.)
        note! (fn [schema [verb noun] name]
                (when-not (.has per-schema schema) (.set per-schema schema (js/Map.)))
                (let [m (.get per-schema schema)
                      clause-key (str verb "|" noun)]
                  (when-not (.has m clause-key) (.set m clause-key #js []))
                  (.push (.get m clause-key) name)))]
    (doseq [e edits]
      (case (:tag e)
        "AddReference" (when-not (new? (:parent e))
                         (note! (:parent e) ["adds" (get relation-words (str (kind-of (:parent e)) " " (:relation e)))]
                                (:child e)))
        "RemoveReference" (note! (:parent e) ["removes" (get relation-words (str (kind-of (:parent e)) " " (:relation e)))]
                                 (:child e))
        "UpsertItemTypeProperty" (when-not (new? (:id e))
                                   (note! (:id e) ["sets" "primitives"] (:prop (:property e))))
        "RemoveItemTypeProperty" (note! (:id e) ["removes" "primitives"] (:prop e))
        "UpsertEnumConst" (when-not (new? (:id e))
                             (note! (:id e) ["sets" (if (= "Unit" (:field (:constant e))) "units" "enumeration constants")]
                                    (const-text (:const (:constant e)))))
        "RemoveEnumConst" (note! (:id e) ["removes" (if (= "Unit" (:field e)) "units" "enumeration constants")]
                                  (const-text (:const e)))
        "UpsertEnumConstProp" (when-not (new? (:id e))
                                 (note! (:id e) ["sets" "validators of"] (const-text (:const e))))
        "RemoveEnumConstProp" (note! (:id e) ["removes" "validators of"] (const-text (:const e)))
        nil))
    (vec
     (remove nil?
             (concat
              (for [[kind names] (sort-by first (group-by #(:kind %) (by-tag "CreateSchema")))]
                (str "Adds " (english-list (sort (map #(:name %) names))) " "
                     (counted kind (count names))))
              [(clause "Removes" nil (map #(:id %) (by-tag "DeleteSchema")))]
              (for [e (sort-by #(:id %) (by-tag "RenameSchema"))]
                (str (:id e) " renamed " (:name e)))
              (for [schema (sort (js/Array.from (.keys per-schema)))
                    :let [m (.get per-schema schema)
                          order ["adds" "sets" "removes"]
                          rank (fn [k] (let [[verb noun] (.split k "|")]
                                         (str (.indexOf order verb) noun)))
                          clauses (for [k (sort-by rank (js/Array.from (.keys m)))
                                        :let [[verb noun] (.split k "|")]]
                                    (clause verb noun (.get m k)))]]
                (str schema ": " (.join (vec clauses) "; ")))
              [(clause "Updates" "descriptions of"
                       (for [e (by-tag "SetDescription") :when (not (new? (:id e)))] (:id e)))
               (clause "Updates" "usage tips of"
                       (for [e (by-tag "SetUsageTips") :when (not (new? (:id e)))] (:id e)))
               ;; a deprecation is worth a sentence even for a new schema
               (clause "Deprecates" nil
                       (for [e (by-tag "SetDeprecated") :when (:deprecated e)] (:id e)))
               (clause "No longer deprecates" nil
                       (for [e (by-tag "SetDeprecated") :when (not (:deprecated e))] (:id e)))])))))
