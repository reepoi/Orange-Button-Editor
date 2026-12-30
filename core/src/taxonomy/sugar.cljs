(ns taxonomy.sugar
  "Syntax sugar (design doc, Export: Syntax sugar). The importer and exporter work with one
  form per kind, the core form; the compact ways OpenAPI has of writing the same schema are
  sugar over it. desugar turns a document in either form into the core form, and
  sugar turns the core form into the sugared one. Both work one schema at a time on plain
  JSON data, and neither changes what a schema accepts:

  1. A one-part allOf is merged into the schema: an object without parents, an array, and an
     element with one item type (a $ref with its metadata beside it).
  2. An inline part sits beside its parents: allOf keeps only the $refs. A composing item
     type gets type: object, which tells it apart from an element.
  3. A lone item schema is a $ref: items: {allOf: [$ref]} is items: {$ref}.
  4. An enumeration of one required primitive sits under that primitive.

  In the core form a schema's metadata is always at its top level, and an array's items are
  always a list.")

(def ^:private annotations
  "Keys that stay at the top level in both forms. examples is dropped on import."
  #{"description" "deprecated" "x-ob-usage-tips" "examples"})

(defn- obj? [x] (and (some? x) (= "object" (js/typeof x)) (not (array? x))))
(defn- has? [o k] (and (obj? o) (js/Object.hasOwn o k)))
(defn- ref? [x] (and (obj? x) (string? (aget x "$ref"))))
(defn- bare-ref? [x] (and (ref? x) (= 1 (count (js/Object.keys x)))))
(defn- keys-of [o] (vec (js/Object.keys o)))

(defn- build
  "A JS object from [key value] pairs in order"
  [pairs]
  (let [o #js {}]
    (doseq [[k v] pairs] (aset o k v))
    o))

(defn- entries [o] (mapv (fn [k] [k (aget o k)]) (keys-of o)))

(defn- inline-part
  "The one allOf entry that is not a $ref, or nil"
  [body]
  (let [a (aget body "allOf")]
    (when (array? a)
      (let [parts (filterv #(not (ref? %)) a)]
        (when (= 1 (count parts)) (first parts))))))

(defn- ref-name [r] (.replace (aget r "$ref") "#/components/schemas/" ""))

;; Whether a primitive is required, in either form: a schema's own required list, its inline
;; part's, or those of what it composes, through $ref or allOf.

(defn required-lookup
  "A function of (schema name, primitive) telling whether the primitive is required."
  [schemas]
  (let [cache (js/Map.)]
    (letfn [(fields [name seen]
              (if (or (contains? seen name) (not (obj? (aget schemas name))))
                #{}
                (if (.has cache name)
                  (.get cache name)
                  (let [body (aget schemas name)
                        seen (conj seen name)
                        own (fn [o] (when (array? (aget o "required")) (set (aget o "required"))))
                        part (inline-part body)
                        refs (concat (when (ref? body) [body])
                                     (when (array? (aget body "allOf")) (filter ref? (aget body "allOf"))))
                        result (set (concat (own body)
                                            (when part (own part))
                                            (mapcat #(vec (fields (ref-name %) seen)) refs)))]
                    (.set cache name result)
                    result))))]
      (fn [name prop] (contains? (fields name #{}) prop)))))

;; Rule 4: an enumeration of one primitive sits under it. part is an item type's structure:
;; the whole body of one that composes nothing, its inline part otherwise.

(defn- enum-field
  "The primitive a top-level oneOf enumerates, when every constant names only it"
  [enum-consts]
  (when (and (array? enum-consts) (pos? (count enum-consts)))
    (let [fields (map (fn [o]
                        (when (and (obj? o) (= ["properties"] (keys-of o)) (obj? (aget o "properties")))
                          (let [ps (keys-of (aget o "properties"))]
                            (when (and (= 1 (count ps)) (has? (aget (aget o "properties") (first ps)) "const"))
                              (first ps)))))
                      enum-consts)]
      (when (and (every? some? fields) (apply = fields)) (first fields)))))

(defn- sugar-enum [part required?]
  (let [enum-consts (aget part "oneOf")
        field (enum-field enum-consts)
        decl (when field (some-> (aget part "properties") (aget field)))]
    (if (and field (obj? decl) (string? (aget decl "type")) (not= "array" (aget decl "type"))
             (not (has? decl "oneOf")) (required? field))
      (build (for [[k v] (entries part) :when (not= "oneOf" k)]
               (if (= "properties" k)
                 [k (build (for [[p d] (entries v)]
                             [p (if (= p field)
                                  (build (conj (entries d)
                                               ["oneOf" (mapv #(aget (aget % "properties") field) enum-consts)]))
                                  d)]))]
                 [k v])))
      part)))

(defn- desugar-enum [part required?]
  (let [props (aget part "properties")
        nested (when (obj? props)
                 (filterv (fn [[_ d]] (and (has? d "oneOf") (not= "array" (aget d "type"))
                                           (array? (aget d "oneOf"))
                                           (every? #(has? % "const") (aget d "oneOf"))))
                          (entries props)))]
    (if (and (= 1 (count nested)) (not (has? part "oneOf")) (required? (first (first nested))))
      (let [[field decl] (first nested)
            enum-consts (mapv #(build [["properties" (build [[field %]])]]) (aget decl "oneOf"))
            after (if (has? part "required") "required" "properties")]
        (build (mapcat (fn [[k v]]
                         (let [v (if (= "properties" k)
                                   (build (for [[p d] (entries v)]
                                            [p (if (= p field)
                                                 (build (for [[dk dv] (entries d) :when (not= "oneOf" dk)] [dk dv]))
                                                 d)]))
                                   v)]
                           (if (= k after) [[k v] ["oneOf" enum-consts]] [[k v]])))
                       (entries part))))
      part)))

;; Rule 3 on an array's items

(defn- sugar-items [items]
  (let [a (when (obj? items) (aget items "allOf"))]
    (if (and (= ["allOf"] (when (obj? items) (keys-of items))) (array? a) (= 1 (count a)) (bare-ref? (first a)))
      (first a)
      items)))

(defn- desugar-items
  "A $ref is the item schema whatever is beside it, since import reads only the $ref"
  [items]
  (if (ref? items) (build [["allOf" [items]]]) items))

;; The kind of a schema in the core form, as the importer classifies it

(defn core-kind [body]
  (cond
    (not (obj? body)) nil
    (= "object" (aget body "type")) (when-not (has? body "allOf") "item_type")
    (array? (aget body "allOf"))
    (let [parts (filterv #(not (ref? %)) (aget body "allOf"))
          part (first parts)]
      (cond (empty? parts) "element"
            (> (count parts) 1) nil
            (= "object" (aget part "type")) "object"
            (= "array" (aget part "type")) "array"
            (nil? (aget part "type")) "item_type"))
    :else nil))

;; Rules 1 and 2. Lifting puts the part's keys where the allOf was, after the type; the
;; references stay in an allOf when there are any. It is left alone when a key would clash.

(defn- lift [body part type-value clash]
  (let [refs (filterv ref? (aget body "allOf"))
        part-keys (filterv #(not= "type" %) (keys-of part))
        top-keys (set (keys-of body))]
    (if (or (some #(contains? top-keys %) part-keys) (some #(contains? clash %) part-keys))
      body
      (build (mapcat (fn [[k v]]
                       (if (= "allOf" k)
                         (concat [["type" type-value]]
                                 (when (seq refs) [["allOf" refs]])
                                 (for [pk part-keys] [pk (aget part pk)]))
                         [[k v]]))
                     (entries body))))))

(defn sugar-schema
  "One schema from the core form to the sugared form. required? tells whether a primitive is
  required in this schema or what it composes."
  [body required?]
  (case (core-kind body)
    "element"
    (let [a (aget body "allOf")]
      (if (and (= 1 (count a)) (bare-ref? (first a)) (not (has? body "$ref")))
        (build (mapcat (fn [[k v]] (if (= "allOf" k) [["$ref" (aget (first a) "$ref")]] [[k v]]))
                       (entries body)))
        body))

    "array"
    (let [part (inline-part body)
          part (build (for [[k v] (entries part)] [k (if (= "items" k) (sugar-items v) v)]))]
      (lift body part "array" #{}))

    "object"
    (lift body (inline-part body) "object" #{"oneOf" "anyOf"})

    "item_type"
    (if-let [part (inline-part body)]
      (lift body (sugar-enum part required?) "object" #{})
      (sugar-enum body required?))

    body))

(defn- with-part
  "body with its inline part replaced by (f part)"
  [body f]
  (let [part (inline-part body)]
    (build (for [[k v] (entries body)]
             [k (if (= "allOf" k) (mapv #(if (identical? % part) (f part) %) v) v)]))))

(defn- gather
  "The sugared form's part keys back into an allOf: the keys for which part-key? holds go,
  in order, into one part, which takes the allOf's place (or the first part key's)."
  [body part-key? type-value]
  (let [refs (when (array? (aget body "allOf")) (vec (aget body "allOf")))
        moved (filterv part-key? (keys-of body))
        part (build (concat (when type-value [["type" type-value]])
                            (for [k moved] [k (aget body k)])))
        slot (or (some #(when (or (= "allOf" %) (= "type" %) (part-key? %)) %) (keys-of body)) "allOf")]
    (build (concat
            (mapcat (fn [[k v]]
                      (cond (= k slot) [["allOf" (conj (or refs []) part)]]
                            (or (= "allOf" k) (= "type" k) (part-key? k)) []
                            :else [[k v]]))
                    (entries body))
            (when-not (has? body slot) [["allOf" (conj (or refs []) part)]])))))

(defn- members? [props]
  (and (obj? props) (every? ref? (map #(aget props %) (keys-of props)))))

(defn desugar-schema
  "One schema, in either form, to the core form."
  [body required?]
  (cond
    (not (obj? body)) body

    ;; already the core form: an allOf with an inline part
    (some? (inline-part body))
    body

    ;; an element with one item type
    (and (ref? body) (not (has? body "type")) (not (has? body "allOf")))
    (build (for [[k v] (entries body)] (if (= "$ref" k) ["allOf" [(build [["$ref" v]])]] [k v])))

    (= "array" (aget body "type"))
    (let [core (gather body #(not (or (contains? annotations %) (= "allOf" %) (= "type" %))) "array")]
      (with-part core (fn [p] (build (for [[k v] (entries p)]
                                       [k (if (= "items" k) (desugar-items v) v)])))))

    (and (= "object" (aget body "type")) (has? body "properties") (members? (aget body "properties")))
    (gather body #(not (or (contains? annotations %) (contains? #{"allOf" "type" "oneOf" "anyOf"} %)))
            "object")

    ;; an item type that composes others
    (and (= "object" (aget body "type")) (array? (aget body "allOf")))
    (with-part (gather body #(not (or (contains? annotations %) (= "allOf" %) (= "type" %))) nil)
               #(desugar-enum % required?))

    (= "object" (aget body "type"))
    (desugar-enum body required?)

    :else body))

(defn- map-schemas [doc f]
  (let [schemas (some-> doc (aget "components") (aget "schemas"))]
    (if-not (obj? schemas)
      doc
      (let [required (required-lookup schemas)
            out (build (for [[name body] (entries schemas)]
                         [name (f body (fn [prop] (required name prop)))]))]
        (build (for [[k v] (entries doc)]
                 [k (if (= "components" k)
                      (build (for [[ck cv] (entries v)] [ck (if (= "schemas" ck) out cv)]))
                      v)]))))))

(defn desugar
  "A document in the sugared or the core form, in the core form"
  [doc]
  (map-schemas doc desugar-schema))

(defn sugar
  "A document in the core form, in the sugared form"
  [doc]
  (map-schemas doc sugar-schema))
