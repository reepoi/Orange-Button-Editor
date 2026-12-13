(ns taxonomy.resolve
  "The resolved definition (design doc, Workspace UI, YAML tab): a schema with every $ref and
  allOf replaced by what it stands for, written as YAML whose comments say where each part
  comes from when it is not the schema's own: an inherited member, a primitive an item type
  declares, the item type whose options are in effect.

  An object or array inside itself stays a $ref, with a comment, so the text is finite.
  Empty descriptions and usage tips are left out, since they say nothing here."
  (:require ["js-yaml$default" :as yaml]
            [taxonomy.export :as export]
            [taxonomy.model :as model :refer [rows-of]]))

;; Data with comments: notes maps an object or array to {key or index: comment}

(defn- note! [notes o k text]
  (when text
    (when-not (.has notes o) (.set notes o #js {}))
    (aset (.get notes o) k text)))

(defn- object
  "A JS object with the given [key value] pairs in order, leaving out nil values"
  [& pairs]
  (let [o #js {}]
    (doseq [[k v] pairs]
      (when (some? v) (aset o k v)))
    o))

(defn- text-or-nil [s] (when-not (= "" s) s))

(defn- english-list [names]
  (let [names (vec names)]
    (if (< (count names) 2)
      (first names)
      (str (.join (vec (butlast names)) ", ") " and " (last names)))))

(defn- from [names] (when (seq names) (str "from " (english-list names))))

;; Item types and elements: their primitives over the lineage

(defn- option-body [o]
  (object ["const" (js/JSON.parse (:const o))]
          ["title" (text-or-nil (:title o))]
          ["description" (text-or-nil (:description o))]))

(defn- option-text
  "An option of a field that is not an array, as the export writes it: under properties,
  with what it requires of the other primitives"
  [o constraints notes self]
  (let [own [(:field o) (option-body o)]
        others (for [[prop c] constraints]
                 [prop (object ["format" (:format c)] ["pattern" (:pattern c)])])
        props (apply object (sort-by first (cons own others)))]
    (doseq [[prop c] constraints :when (not= self (:from c))]
      (note! notes props prop (from [(:from c)])))
    (object ["properties" props])))

(defn- primitive-part
  "properties, required and oneOf of an element or item type, resolved over its lineage"
  [mdl name notes]
  (let [{:keys [decls options]} (model/primitives mdl name)
        props (sort-by :prop (js/Array.from (.values decls)))
        array? (fn [field] (some #(and (= field (:prop %)) (= 1 (:is_array %))) props))
        options-of (fn [field]
                     (when-let [{:keys [rows]} (get options field)]
                       (vec (for [o rows]
                              (if (array? field)
                                ;; an array's options are its items' values themselves
                                (option-body o)
                                (option-text o (model/option-constraints mdl name field (:const o)) notes name))))))
        owner-note (fn [field label]
                     (let [owner (:owner (get options field))]
                       (when (and owner (not= owner name)) (str label (from [owner])))))
        properties (when (seq props)
                     (let [o #js {}]
                       (doseq [p props
                               :let [restrict [["format" (:format p)] ["pattern" (:pattern p)]]
                                     body (if (= 1 (:is_array p))
                                            (let [items (apply object ["type" (:json_type p)]
                                                               (conj restrict ["oneOf" (options-of (:prop p))]))]
                                              (note! notes items "oneOf" (owner-note (:prop p) "options "))
                                              (object ["type" "array"] ["items" items]
                                                      ["uniqueItems" (when (= 1 (:unique_items p)) true)]))
                                            (apply object ["type" (:json_type p)] restrict))]]
                         (aset o (:prop p) body)
                         (note! notes o (:prop p) (from (remove #(= name %) (:sources p)))))
                       o))
        top-fields (remove array? ["Value" "Unit"])
        top-options (vec (mapcat options-of top-fields))
        required (vec (keep #(when (= 1 (:required %)) (:prop %)) props))
        part [["properties" properties]
              ["required" (when (seq required) required)]
              ["oneOf" (when (seq top-options) top-options)]]]
    {:pairs part
     :oneOf-note (let [notes-of (keep #(owner-note % (str % " options ")) top-fields)]
                   (when (seq notes-of) (.join (vec notes-of) "; ")))}))

;; Any schema

(declare resolved)

(defn- with-metadata
  "description, deprecated, type, then the body, then usage tips"
  [s type body-pairs]
  (apply object (concat [["description" (text-or-nil (:description s))]
                         ["deprecated" (when (= 1 (:deprecated s)) true)]
                         ["type" type]]
                        body-pairs
                        [["x-ob-usage-tips" (text-or-nil (:usage_tips s))]])))

(defn- merge-all
  "The schemas an array's items must all match, as one: members and required together, and
  their enumerations (and any left as a $ref) under allOf when more than one has some"
  [parts names notes]
  (let [props #js {}
        required #js []
        one-ofs #js []]
    (doseq [[part n] (map vector parts names)]
      ;; a schema left as a $ref still has to hold
      (when (aget part "$ref") (.push one-ofs part))
      (when-let [ps (aget part "properties")]
        (doseq [k (js/Object.keys ps) :when (not (js/Object.hasOwn props k))]
          (aset props k (aget ps k))
          (note! notes props k (from [n]))))
      (doseq [r (or (aget part "required") [])] (when-not (.includes required r) (.push required r)))
      (when-let [o (aget part "oneOf")] (.push one-ofs (object ["oneOf" o]))))
    (object ["type" "object"]
            ["properties" (when (pos? (count (js/Object.keys props))) props)]
            ["required" (when (pos? (count required)) required)]
            ["oneOf" (when (and (= 1 (count one-ofs)) (aget (first one-ofs) "oneOf"))
                       (aget (first one-ofs) "oneOf"))]
            ["allOf" (when (or (< 1 (count one-ofs)) (some-> (first one-ofs) (aget "$ref")))
                       one-ofs)])))

(defn- nested? [mdl name] (contains? #{"object" "array"} (:kind (.get (:schemas mdl) name))))

(defn- closed? [mdl name on-path depth]
  (and (nested? mdl name) (not (contains? on-path name)) (<= depth 0)))

(defn- why-ref
  "Why an object or array stays a $ref at this place, or nil when it is resolved. A closed
  one names its level, as the tab's Open level button counts them: one more than the schemas
  it is inside."
  [ctx name on-path depth]
  (let [mdl (:mdl ctx)]
    (when (nested? mdl name)
      (cond (contains? on-path name) (str name " is open above")
            (<= depth 0) (str "open level " (inc (count on-path)) " to see it")))))

(defn- joined [& parts] (let [ps (remove nil? parts)] (when (seq ps) (.join (vec ps) "; "))))

(defn- depth-at
  "The depth a schema is resolved with at path: one level more where the reader opened it,
  though it is below the depth"
  [ctx name on-path depth path]
  (if (and (closed? (:mdl ctx) name on-path depth) (.has (:open ctx) (js/JSON.stringify (clj->js path))))
    1
    depth))

(declare resolved)

(defn- object-variants
  "An object's variants over its lineage as body pairs: one oneOf or anyOf list, or an allOf
  of them when several schemas in the lineage have some. Each entry says which object it is
  (it is written out, so its name is gone), and where the list is inherited from."
  [ctx name path child]
  (let [groups (model/variants (:mdl ctx) name)
        listed (fn [[owner relation children] at]
                 (let [cs (vec (map-indexed (fn [i c] (child c (conj at relation (str i)))) children))
                       list (mapv :value cs)]
                   (doseq [[i c] (map-indexed vector children)]
                     (note! (:notes ctx) list i
                            (joined (or (:why (nth cs i)) c) (when (not= owner name) (from [owner])))))
                   [relation list]))]
    (case (count groups)
      0 []
      1 [(listed (first groups) path)]
      [["allOf" (vec (map-indexed (fn [i g] (object (listed g (conj path "allOf" (str i))))) groups))]])))

(defn- resolved-body
  [ctx name on-path depth path]
  (let [{:keys [mdl notes]} ctx
        s (.get (:schemas mdl) name)
        kind (:kind s)
        on-path (conj on-path name)
        depth (dec depth)
        ;; a child: its path, the depth it gets there, the comment on why it stays a $ref
        child (fn [c p] (let [d (depth-at ctx c on-path depth p)]
                          {:value (resolved ctx c on-path d p) :why (why-ref ctx c on-path d)}))]
    (case kind
      ("element" "item_type")
      (let [{:keys [pairs oneOf-note]} (primitive-part mdl name notes)
            o (with-metadata s "object" pairs)]
        (note! notes o "oneOf" oneOf-note)
        o)

      "object"
      (let [props #js {}]
        ;; its members' keys drill into them, as members of this object
        (.set (:members-of ctx) props name)
        (doseq [[m owner] (model/members mdl name)]
          (let [{:keys [value why]} (child m (conj path "properties" m))]
            (aset props m value)
            (note! notes props m (joined (when (not= owner name) (from [owner])) why))))
        (with-metadata s "object"
          (concat [["properties" (when (pos? (count (js/Object.keys props))) props)]]
                  (object-variants ctx name path child))))

      "array"
      (let [refs (vec (rows-of (:refs mdl) name))
            relation (:relation (first refs))
            children (mapv :child refs)
            items (case (if (and (= "allOf" relation) (= 1 (count children))) "one" relation)
                    ;; one item schema (a one-entry allOf)
                    "one" (let [{:keys [value why]} (child (first children) (conj path "items"))]
                            ;; the item's name, or why it stays a $ref, whose line names it
                            {:value value :note (or why (first children))})
                    ("oneOf" "anyOf") (let [cs (vec (map-indexed (fn [i c] (child c (conj path "items" relation (str i))))
                                                                 children))
                                            list (mapv :value cs)]
                                        (doseq [[i c] (map-indexed vector children)]
                                          (note! notes list i (or (:why (nth cs i)) c)))
                                        {:value (object [relation list])})
                    "allOf" {:value (merge-all (vec (map-indexed (fn [i c] (:value (child c (conj path "items" (str i)))))
                                                                 children))
                                               children notes)}
                    nil)
            o (with-metadata s "array" [["items" (:value items)]])]
        (note! notes o "items" (:note items))
        o))))

(defn- resolved
  "A schema resolved, or a $ref when it is an object or array open above or below the depth.
  A $ref below the depth is counted in the :closed of ctx, and its path kept in :paths, so
  the reader can open that one."
  [ctx name on-path depth path]
  (if (why-ref ctx name on-path depth)
    (let [r (object ["$ref" (str "#/components/schemas/" name)])]
      (when (closed? (:mdl ctx) name on-path depth)
        (.add (:closed ctx) name)
        (.set (:paths ctx) r path))
      r)
    (resolved-body ctx name on-path depth path)))

;; YAML with comments

(defn- scalar-text
  "One scalar or empty collection as the export writes it. A multi-line string is a block
  scalar, whose lines js-yaml indents by two: they go two further than the indent given."
  [v indent]
  (let [t (.replace (yaml/dump v export/yaml-options) #"\n$" "")]
    (.replaceAll t "\n" (str "\n" indent))))

(defn- one-line [c] (.replaceAll c (js/RegExp. "\\s+" "g") " "))

(defn- comment-text [c] (when c (str "  # " (one-line c))))

(defn- collection? [v]
  (and (some? v) (= "object" (js/typeof v))
       (pos? (count (if (array? v) v (js/Object.keys v))))))

(defn- link
  "What a key's line links to: a member drills into its schema, as a member of the object
  (:in); a $ref below the depth opens there (:open, its path)"
  [ctx v k]
  (cond (.has (:members-of ctx) v) {:in (.get (:members-of ctx) v)}
        (and (= "$ref" k) (.has (:paths ctx) v)) {:open (.get (:paths ctx) v)}))

(defn- emit
  "Pushes [code comment link] per entry onto out; code may span lines (a block scalar), and
  its comment goes on its first line, after a block scalar's header, where YAML allows one"
  [ctx v indent out]
  (let [ns (or (.get (:notes ctx) v) #js {})]
    (if (array? v)
      ;; noArrayIndent, as in the export: items at their key's indent
      (doseq [[i x] (map-indexed vector v)]
        (when-let [c (aget ns i)] (.push out #js [indent (str "# " (one-line c)) nil]))
        (if (collection? x)
          (let [start (count out)]
            (emit ctx x (str indent "  ") out)
            (let [[code c l] (aget out start)]
              (aset out start #js [(str indent "- " (.slice code (+ 2 (count indent)))) c l])))
          (.push out #js [(str indent "- " (scalar-text x indent)) nil nil])))
      (doseq [k (js/Object.keys v)
              :let [x (aget v k)
                    key (scalar-text k indent)
                    c (comment-text (aget ns k))]]
        (if (collection? x)
          (do (.push out #js [(str indent key ":") c (link ctx v k)])
              (emit ctx x (if (array? x) indent (str indent "  ")) out))
          (.push out #js [(str indent key ": " (scalar-text x indent)) c (link ctx v k)]))))))

(defn- lines
  "The text's lines as [code comment link], comment \"\" when there is none, link nil"
  [entries]
  (vec (mapcat (fn [[code c l]]
                 (let [[first-line & more] (.split code "\n")]
                   (cons [first-line (or c "") l] (map (fn [x] [x "" nil]) more))))
               entries)))

(defn resolved-in
  "{:data :yaml :lines :closed} for the named schema, from a model already read: the
  resolved definition as JSON data, as commented YAML under the schema's name (as it would
  sit in components.schemas), and as that text's lines split into
  [code comment link]; opened depth objects and arrays deep (nil for all of it), and one
  level more at each path in open, a list of paths of $refs below the depth, such as
  [\"properties\" \"Devices\" \"items\"]. closed counts the schemas left as a $ref
  below the depth."
  ([mdl name depth] (resolved-in mdl name depth []))
  ([mdl name depth open]
   (when-not (.get (:schemas mdl) name)
     (throw (js/Error. (str "no schema named " name))))
   (let [ctx {:mdl mdl :notes (js/Map.) :closed (js/Set.)
              :open (js/Set. (map #(js/JSON.stringify (clj->js %)) open))
              :paths (js/Map.) :members-of (js/Map.)}
         data (resolved ctx name #{} (if (nil? depth) js/Infinity depth) [])
         out #js []
         _ (emit ctx (object [name data]) "" out)
         ls (lines out)]
     {:data data
      :lines ls
      :yaml (str (.join (mapv (fn [[code c]] (str code c)) ls) "\n") "\n")
      :closed (.-size (:closed ctx))})))

(defn resolved-yaml
  "The named schema's whole resolved definition as commented YAML"
  [conn name]
  (:yaml (resolved-in (model/model conn) name nil)))
