(ns taxonomy.example
  "Example generation (design doc, Workspace UI, Example tab): a random instance of a schema
  that follows its enumerations, patterns, formats and types.

  Every node draws from its own generator, seeded from the seed and the node's path, so a
  node's value does not depend on how deep the example is opened or on its siblings: opening
  a level shows exactly what Copy and Download would. Nodes below the depth limit come back
  as null and are listed in :collapsed with their path and schema."
  (:require ["randexp$default" :as RandExp]
            [taxonomy.db :as db]))

;; Seeded randomness

(defn- hash32
  "FNV-1a hash of a string"
  [s]
  (let [h (atom 2166136261)]
    (dotimes [i (count s)]
      (reset! h (js/Math.imul (bit-xor @h (.charCodeAt s i)) 16777619)))
    (unsigned-bit-shift-right @h 0)))

(defn- generator
  "A mulberry32 generator: a function returning floats in [0, 1)"
  [seed]
  (let [state (atom (unsigned-bit-shift-right seed 0))]
    (fn []
      (swap! state #(unsigned-bit-shift-right (+ % 0x6D2B79F5) 0))
      (let [t @state
            t (js/Math.imul (bit-xor t (unsigned-bit-shift-right t 15)) (bit-or t 1))
            t (bit-xor t (+ t (js/Math.imul (bit-xor t (unsigned-bit-shift-right t 7)) (bit-or t 61))))]
        (/ (unsigned-bit-shift-right (bit-xor t (unsigned-bit-shift-right t 14)) 0) 4294967296)))))

(defn- rng-at [seed path] (generator (hash32 (str seed "/" (.join path "/")))))

(defn- int-in "An integer from lo to hi, inclusive" [rnd lo hi] (+ lo (js/Math.floor (* (rnd) (inc (- hi lo))))))

(defn- pick [rnd xs] (nth xs (int-in rnd 0 (dec (count xs)))))

;; Values

(def ^:private words ["alpha" "bravo" "cedar" "delta" "ember" "fjord" "grove" "harbor" "iris" "juniper"
                      "kestrel" "lumen" "meadow" "nova" "orchid" "prairie" "quartz" "river" "sierra" "tundra"])

(def ^:private offsets ["Z" "-08:00" "-05:00" "+00:00" "+01:00" "+05:30" "+09:00"])

(defn- pad [n width] (.padStart (str n) width "0"))

(defn- random-date-parts [rnd]
  (let [start (js/Date.UTC 2000 0 1)
        end (js/Date.UTC 2030 11 31 23 59 59)
        d (js/Date. (+ start (js/Math.floor (* (rnd) (- end start)))))]
    d))

(defn- date-text [d]
  (str (.getUTCFullYear d) "-" (pad (inc (.getUTCMonth d)) 2) "-" (pad (.getUTCDate d) 2)))

(defn- date-time-text [d offset]
  (str (date-text d) "T" (pad (.getUTCHours d) 2) ":" (pad (.getUTCMinutes d) 2) ":"
       (pad (.getUTCSeconds d) 2) offset))

(defn- from-pattern [rnd pattern]
  (let [r (RandExp. (js/RegExp. pattern "u"))]
    (set! (.-max r) 4)
    (set! (.-randInt r) (fn [lo hi] (int-in rnd lo hi)))
    (.gen r)))

(defn- scalar
  "A random value of one primitive's item type, given its type, format and pattern"
  [rnd {:keys [prop json_type format pattern]}]
  (cond
    (and (= "integer" json_type) (contains? #{"Decimals" "Precision"} prop)) (int-in rnd 0 6)
    pattern (from-pattern rnd pattern)
    (= "date" format) (date-text (random-date-parts rnd))
    (= "date-time" format) (date-time-text (random-date-parts rnd) (pick rnd offsets))
    (= "string" json_type) (str (pick rnd words) "-" (int-in rnd 1 999))
    (= "integer" json_type) (int-in rnd 0 1000)
    (= "number" json_type) (/ (int-in rnd 0 100000) 100)
    (= "boolean" json_type) (< (rnd) 0.5)
    :else nil))

;; The taxonomy, read once per call into maps, since a full example visits thousands of nodes

(defn- group [rows key-fn]
  (let [m (js/Map.)]
    (doseq [r rows]
      (let [k (key-fn r)]
        (when-not (.has m k) (.set m k #js []))
        (.push (.get m k) r)))
    m))

(defn model
  "The taxonomy as maps, read once; reuse it for many examples of an unchanged database"
  [conn]
  {:schemas (let [m (js/Map.)]
              (doseq [s (db/rows conn "SELECT id, name, kind FROM schema")] (.set m (:name s) s))
              m)
   :refs (group (db/rows conn "SELECT p.name AS parent, r.relation, c.name AS child, c.kind
                               FROM schema_reference r JOIN schema p ON p.id = r.parent_id
                               JOIN schema c ON c.id = r.child_id ORDER BY c.name")
                #(:parent %))
   :lineage (group (db/rows conn "SELECT s.name, a.name AS ancestor FROM lineage l
                                  JOIN schema s ON s.id = l.id JOIN schema a ON a.id = l.ancestor_id
                                  ORDER BY a.name")
                   #(:name %))
   :props (group (db/rows conn "SELECT s.name AS schema, p.* FROM item_type_property p
                                JOIN schema s ON s.id = p.item_type_id ORDER BY p.prop")
                 #(:schema %))
   :options (group (db/rows conn "SELECT s.name AS schema, o.field, o.const FROM enum_option o
                                  JOIN schema s ON s.id = o.schema_id ORDER BY o.const")
                   #(str (:schema %) " " (:field %)))
   :option-props (group (db/rows conn "SELECT s.name AS schema, q.* FROM enum_option_prop q
                                       JOIN schema s ON s.id = q.schema_id")
                        #(str (:schema %) " " (:field %) " " (:const %)))})

(defn- rows-of [m k] (or (.get m k) #js []))

(defn- ancestors-of [mdl name] (mapv #(:ancestor %) (rows-of (:lineage mdl) name)))

(defn- primitives
  "The primitives of an element or item type over its lineage: each prop's declaration (one
  per prop, since the rules make the lineage agree, keeping any format or pattern), and the
  options in effect for each enumerated field (the narrowest set, i.e. their intersection)"
  [mdl name]
  (let [lineage (ancestors-of mdl name)
        decls (js/Map.)]
    (doseq [a lineage p (rows-of (:props mdl) a)]
      (let [old (.get decls (:prop p))]
        (.set decls (:prop p)
              (if old
                (assoc old :format (or (:format old) (:format p)) :pattern (or (:pattern old) (:pattern p))
                       :required (max (:required old) (:required p))
                       :unique_items (max (:unique_items old) (:unique_items p)))
                p))))
    {:decls decls
     :options (into {} (for [field ["Unit" "Value"]
                             :let [sets (keep (fn [a] (let [os (rows-of (:options mdl) (str a " " field))]
                                                         (when (seq os) [a (mapv #(:const %) os)])))
                                              lineage)]
                             :when (seq sets)]
                         [field (let [[owner consts] (first (sort-by #(count (second %)) sets))]
                                  {:owner owner
                                   :consts (filterv (fn [c] (every? (fn [[_ cs]] (some #(= c %) cs)) sets)) consts)})]))}))

(defn- satisfies?
  "Whether a const's value meets a constraint {:format :pattern}"
  [c {:keys [format pattern]}]
  (let [v (js/JSON.parse c)]
    (and (or (nil? format) (db/format-ok? format v))
         (or (nil? pattern) (and (string? v) (.test (js/RegExp. pattern "u") v))))))

(defn- option-constraints
  "{prop {:format :pattern}} that choosing an option puts on the other primitives, from any
  item type in the lineage that has the option"
  [mdl name field c]
  (into {} (for [a (ancestors-of mdl name)
                 q (rows-of (:option-props mdl) (str a " " field " " c))]
             [(:prop q) {:format (:format q) :pattern (:pattern q)}])))

(defn- primitive-instance
  "An element's or item type's value: every primitive it declares. Enumerated fields are
  drawn first, Unit before Value, so an option's constraints (a unit's pattern for Value)
  apply to what follows; a unit is drawn only if some Value option meets its constraint."
  [mdl name rnd]
  (let [{:keys [decls options]} (primitives mdl name)
        out #js {}
        extra (js/Map.)
        consts-of (fn [field] (:consts (get options field)))
        usable (fn [field cs]
                 (let [c (.get extra field)]
                   (if c (filterv #(satisfies? % c) cs) cs)))]
    (doseq [field ["Unit" "Value"]
            :let [p (.get decls field)
                  consts (usable field (consts-of field))
                  ;; options whose constraints leave every enumerated field something to pick
                  consts (let [ok (filterv (fn [c]
                                             (every? (fn [[prop constraint]]
                                                       (let [others (consts-of prop)]
                                                         (or (empty? others)
                                                             (some #(satisfies? % constraint) others))))
                                                     (option-constraints mdl name field c)))
                                           consts)]
                           (if (seq ok) ok consts))]
            :when (and p (seq consts))]
      (if (= 1 (:is_array p))
        (let [n (int-in rnd 1 (min 3 (count consts)))
              pool (atom (vec consts))
              picked (if (= 1 (:unique_items p))
                       (vec (for [_ (range n)]
                              (let [c (pick rnd @pool)]
                                (swap! pool (fn [xs] (filterv #(not= c %) xs)))
                                c)))
                       (vec (for [_ (range n)] (pick rnd consts))))]
          (aset out field (mapv #(js/JSON.parse %) picked)))
        (let [c (pick rnd consts)]
          (aset out field (js/JSON.parse c))
          (doseq [[prop constraint] (option-constraints mdl name field c)]
            (.set extra prop constraint)))))
    ;; the rest, by name
    (doseq [prop (sort (js/Array.from (.keys decls)))
            :when (not (js/Object.hasOwn out prop))
            :let [p (.get decls prop)
                  c (.get extra prop)
                  spec (if c (assoc p :format (:format c) :pattern (:pattern c)) p)]]
      (aset out prop (if (= 1 (:is_array p))
                       (vec (for [_ (range (int-in rnd 1 3))] (scalar rnd spec)))
                       (scalar rnd spec))))
    ;; a period ends after it starts
    (when (and (string? (aget out "StartTime")) (string? (aget out "EndTime"))
               (= "date-time" (:format (.get decls "EndTime"))))
      (let [start (aget out "StartTime")
            offset (.at (.match start #"(Z|[+-]\d\d:\d\d)$") 0)
            ms (+ (js/Date.parse start) (* 3600000 (int-in rnd 1 48)))
            shifted (js/Date. (+ ms (if (= "Z" offset) 0
                                        (* (if (= "-" (.charAt offset 0)) -1 1)
                                           60000 (+ (* 60 (js/Number (.slice offset 1 3)))
                                                    (js/Number (.slice offset 4 6)))))))]
        (aset out "EndTime" (date-time-text shifted offset))))
    out))

(defn- members
  "An object's members, its own and inherited, by name"
  [mdl name]
  (sort (distinct (for [a (ancestors-of mdl name)
                        r (rows-of (:refs mdl) a)
                        :when (= "properties" (:relation r))]
                    (:child r)))))

(def ^:private omit
  "Marks a node left out of the example"
  #js {})

(defn- instance
  [mdl seed name path depth on-path collapsed]
  (let [s (.get (:schemas mdl) name)
        kind (:kind s)
        rnd (rng-at seed path)
        nested? (contains? #{"object" "array"} kind)]
    (cond
      (contains? #{"element" "item_type"} kind) (primitive-instance mdl name rnd)

      ;; an object or array inside itself is left out, which is valid since no member is
      ;; required: the example stays finite
      (and nested? (contains? on-path name))
      omit

      ;; below the depth limit: closed, for the UI to open
      (and nested? (<= depth 0))
      (do (.push collapsed {:path path :schema name}) nil)

      (= "object" kind)
      (let [out #js {}
            on-path (conj on-path name)]
        (doseq [m (members mdl name)]
          (let [v (instance mdl seed m (conj path m) (dec depth) on-path collapsed)]
            (when-not (identical? v omit) (aset out m v))))
        out)

      (= "array" kind)
      (let [refs (rows-of (:refs mdl) name)
            relation (:relation (first refs))
            n (if (some #(= "element" (:kind %)) refs) (int-in rnd 1 3) 1)
            on-path (conj on-path name)]
        (filterv #(not (identical? % omit))
         (for [i (range n)
                   :let [item-path (conj path i)
                         item-rnd (rng-at seed (conj item-path "choice"))
                         child (case relation
                                 ("oneOf" "anyOf") (:child (pick item-rnd refs))
                                 (:child (first refs)))]]
               (if (= "allOf" relation)
                 ;; every listed schema holds: their members together
                 (let [out #js {}]
                   (doseq [r refs]
                     (let [v (instance mdl seed (:child r) item-path (dec depth) on-path collapsed)]
                       (when (and (some? v) (not (identical? v omit))) (js/Object.assign out v))))
                   out)
                 (instance mdl seed child item-path (dec depth) on-path collapsed)))))

      :else nil)))

(defn generate-in
  "generate, from a model already read"
  [mdl schema-name seed depth]
  (let [collapsed #js []]
    (when-not (.get (:schemas mdl) schema-name)
      (throw (js/Error. (str "no schema named " schema-name))))
    {:value (let [v (instance mdl seed schema-name [] (if (nil? depth) js/Infinity depth) #{} collapsed)]
            (if (identical? v omit) nil v))
     :collapsed (vec collapsed)}))

(defn generate
  "{:value :collapsed} for a random instance of the named schema. depth limits how many
  objects and arrays deep it opens (nil for all of it); collapsed lists the nodes left
  closed as {:path :schema}."
  [conn schema-name seed depth]
  (generate-in (model conn) schema-name seed depth))
