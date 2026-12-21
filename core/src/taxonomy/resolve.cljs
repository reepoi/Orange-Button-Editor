(ns taxonomy.resolve
  "The OpenAPI tab's definition (design doc, Workspace UI, OpenAPI tab): a schema as the file
  writes it, with every $ref to an element replaced by that
  element's resolved definition, its item types merged. Other $refs, and parents, stay as
  written. Written as YAML whose comments name an inlined element where its name would be
  lost, and where a primitive or an enumeration comes from.

  Empty descriptions and usage tips of an inlined element are left out, since they say
  nothing there. An enumeration constant keeps its title and description even when empty, as the export
  writes it."
  (:require ["js-yaml$default" :as yaml]
            [taxonomy.export :as export]
            [taxonomy.sugar :as sugar]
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

(defn- enum-const-body
  "An enumeration constant as the export writes it: const, title and description, even when empty"
  [o]
  (object ["const" (js/JSON.parse (:const o))] ["title" (:title o)] ["description" (:description o)]))

(defn- enum-const-text
  "An enumeration constant of a field that is not an array, as the export writes it: under properties,
  with what it requires of the other primitives"
  [o constraints notes self]
  (let [own [(:field o) (enum-const-body o)]
        others (for [[prop c] constraints]
                 [prop (object ["format" (:format c)] ["pattern" (:pattern c)])])
        props (apply object (sort-by first (cons own others)))]
    (doseq [[prop c] constraints :when (not= self (:from c))]
      (note! notes props prop (from [(:from c)])))
    (object ["properties" props])))

(defn- primitive-part
  "properties, required and oneOf of an element or item type, resolved over its lineage. An
  enumeration of one required primitive whose constants constrain nothing else sits under that
  primitive, as the file writes it."
  [mdl name notes]
  (let [{:keys [decls enum-consts]} (model/primitives mdl name)
        props (sort-by :prop (js/Array.from (.values decls)))
        array? (fn [field] (some #(and (= field (:prop %)) (= 1 (:is_array %))) props))
        top-fields (remove array? ["Value" "Unit"])
        enumerated (filterv #(get enum-consts %) top-fields)
        nested (when (= 1 (count enumerated))
                 (let [f (first enumerated)]
                   (when (and (some #(and (= f (:prop %)) (= 1 (:required %))) props)
                              (every? #(zero? (count (js/Object.keys (model/enum-const-constraints mdl name f (:const %)))))
                                      (:rows (get enum-consts f))))
                     f)))
        enum-consts-of (fn [field]
                     (when-let [{:keys [rows]} (get enum-consts field)]
                       (vec (for [o rows]
                              (if (or (array? field) (= field nested))
                                ;; an array's enumeration constants are its items' values themselves, and so
                                ;; are those under their primitive
                                (enum-const-body o)
                                (enum-const-text o (model/enum-const-constraints mdl name field (:const o)) notes name))))))
        owner-note (fn [field label]
                     (let [owner (:owner (get enum-consts field))]
                       (when (and owner (not= owner name)) (str label (from [owner])))))
        properties (when (seq props)
                     (let [o #js {}]
                       (doseq [p props
                               :let [restrict [["format" (:format p)] ["pattern" (:pattern p)]]
                                     body (cond
                                            (= 1 (:is_array p))
                                            (let [items (apply object ["type" (:json_type p)]
                                                               (conj restrict ["oneOf" (enum-consts-of (:prop p))]))]
                                              (note! notes items "oneOf" (owner-note (:prop p) "enumeration "))
                                              (object ["type" "array"] ["items" items]
                                                      ["uniqueItems" (when (= 1 (:unique_items p)) true)]))

                                            (= nested (:prop p))
                                            (let [d (apply object ["type" (:json_type p)]
                                                           (conj restrict ["oneOf" (enum-consts-of (:prop p))]))]
                                              (note! notes d "oneOf" (owner-note (:prop p) "enumeration "))
                                              d)

                                            :else (apply object ["type" (:json_type p)] restrict))]]
                         (aset o (:prop p) body)
                         (note! notes o (:prop p) (from (remove #(= name %) (:sources p)))))
                       o))
        top-enum-consts (vec (mapcat enum-consts-of (remove #(= nested %) top-fields)))
        required (vec (keep #(when (= 1 (:required %)) (:prop %)) props))
        part [["properties" properties]
              ["required" (when (seq required) required)]
              ["oneOf" (when (seq top-enum-consts) top-enum-consts)]]]
    {:pairs part
     :oneOf-note (let [notes-of (keep #(owner-note % (str % " enumeration ")) (remove #(= nested %) top-fields))]
                   (when (seq notes-of) (.join (vec notes-of) "; ")))}))

;; An element, resolved; any schema, with the elements it refers to resolved in place

(defn- with-metadata
  "description, deprecated, type, then the body, then usage tips"
  [s type body-pairs]
  (apply object (concat [["description" (text-or-nil (:description s))]
                         ["deprecated" (when (= 1 (:deprecated s)) true)]
                         ["type" type]]
                        body-pairs
                        [["x-ob-usage-tips" (text-or-nil (:usage_tips s))]])))

(defn- element-body [ctx name]
  (let [{:keys [mdl notes]} ctx
        {:keys [pairs oneOf-note]} (primitive-part mdl name notes)
        o (with-metadata (.get (:schemas mdl) name) "object" pairs)]
    (note! notes o "oneOf" oneOf-note)
    o))

(defn- ref-name [v]
  (when (and (some? v) (= "object" (js/typeof v)) (not (array? v))
             (= ["$ref"] (vec (js/Object.keys v))) (string? (aget v "$ref")))
    (.replace (aget v "$ref") "#/components/schemas/" "")))

(defn- element-ref
  "The element a bare $ref names, or nil"
  [ctx v]
  (when-let [n (ref-name v)]
    (when (= "element" (:kind (.get (:schemas (:mdl ctx)) n))) n)))

(defn- inlined
  "v with every $ref to an element replaced by its resolved definition. Where the element's
  name would be lost, under items or in a list, a comment keeps it; a member's key is its
  name already. The members of the object being shown drill into them."
  [ctx v parent-key]
  (let [notes (:notes ctx)]
    (cond
      (element-ref ctx v) (element-body ctx (element-ref ctx v))

      (array? v)
      (let [out (mapv #(inlined ctx % nil) v)]
        (doseq [[i x] (map-indexed vector v)]
          (when-let [n (element-ref ctx x)] (note! notes out i n)))
        out)

      (and (some? v) (= "object" (js/typeof v)))
      (let [o #js {}]
        (doseq [k (js/Object.keys v)
                :let [x (aget v k)]]
          (aset o k (inlined ctx x k))
          (when (and (not= "properties" parent-key) (element-ref ctx x))
            (note! notes o k (element-ref ctx x))))
        (when (and (= "properties" parent-key) (:members-in ctx))
          (.set (:members-of ctx) o (:members-in ctx)))
        o)

      :else v)))

(defn- definition-data
  "The named schema's definition as JSON data"
  [ctx conn name]
  (let [{:keys [mdl]} ctx
        s (.get (:schemas mdl) name)]
    (if (= "element" (:kind s))
      (element-body ctx name)
      (let [core (export/schema-json conn name)
            required (fn [prop] (some #(and (= prop (:prop %)) (= 1 (:required %)))
                                      (js/Array.from (.values (:decls (model/primitives mdl name))))))
            body (sugar/sugar-schema core required)]
        (inlined (assoc ctx :members-in (when (= "object" (:kind s)) name)) body nil)))))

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
  (:in); a $ref goes to the schema it names (:ref)"
  [ctx v k]
  (cond (.has (:members-of ctx) v) {:in (.get (:members-of ctx) v)}
        (and (= "$ref" k) (string? (aget v k))) {:ref (.replace (aget v k) "#/components/schemas/" "")}))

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

(defn definition-in
  "{:data :yaml :lines} for the named schema, from a model already read: its definition as
  JSON data, as commented YAML under the schema's name (as it would sit in
  components.schemas), and as that text's lines split into [code comment link]."
  [conn mdl name]
  (when-not (.get (:schemas mdl) name)
    (throw (js/Error. (str "no schema named " name))))
  (let [ctx {:mdl mdl :notes (js/Map.) :members-of (js/Map.)}
        data (definition-data ctx conn name)
        out #js []
        _ (emit ctx (object [name data]) "" out)
        ls (lines out)]
    {:data data
     :lines ls
     :yaml (str (.join (mapv (fn [[code c]] (str code c)) ls) "\n") "\n")}))

(defn definition-yaml
  "The named schema's definition as commented YAML"
  [conn name]
  (:yaml (definition-in conn (model/model conn) name)))
