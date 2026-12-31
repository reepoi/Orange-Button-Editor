(ns source
  "Reading a taxonomy from where it is: built in, a file from disk, or GitHub."
  (:require ["../core/out/taxonomy/import.mjs" :as import]
            [github :as github]
            ["../Master-OB-OpenAPI.yaml?url$default" :as bundled-url]))

(defn ^:async read-source
  "{:text} for a source, and for a GitHub one :github {:repo :sha :path} and the branch it is
  on (:branch, :default) too; for a pull request also :baseText and :pull, the bar's facts"
  [source]
  (case (.-kind source)
    "text" {:text (.-text source)}
    "bundled" {:text (js-await (.text (js-await (js/fetch bundled-url))))}
    "github" (let [repo (str (.-owner source) "/" (.-repo source))
                   {:keys [text sha path branch default]} (js-await (github/open-text (.-owner source) (.-repo source) (.-ref source)))]
               {:text text :github {:repo repo :sha sha :path path}
                :branch (when branch {:repo repo :branch branch}) :default default})
    "pull" (let [repo (str (.-owner source) "/" (.-repo source))
                 r (js-await (github/open-pull (.-owner source) (.-repo source) (.-number source)))]
             {:text (:text r) :github {:repo repo :sha (:sha r) :path (:path r)}
              :branch (when-let [b (:branch r)] {:repo (:repo b) :branch (:name b)})
              :baseText (:baseText r) :pull (:pull r)})))

(defn ^:async import-text
  "What a source holds, imported: {:db :problems}. A repository's JSON from before the YAML
  conversion says what to do about it."
  [{:keys [text] origin :github}]
  (try (js-await (import/import-yaml text))
       (catch :default e
         (throw (if (and origin (.endsWith (:path origin) ".json"))
                  (js/Error. (str (:repo origin) " holds only " (:path origin)
                                  ", which is not in the form the editor reads (" (.-message e)
                                  "). Open the bundled file and save it to GitHub to add "
                                  github/taxonomy-file " beside it."))
                  e)))))

(defn ^:async import-base
  "A base's text as a database; nil without one, or when the editor cannot read it (the JSON
  from before the YAML conversion)"
  [text]
  (when text
    (try (:db (js-await (import/import-yaml text)))
         (catch :default _ nil))))
