(ns github
  "GitHub, through its REST API, which accepts requests from any origin (design doc, GitHub
  integration). The token is a pasted personal access token for now; sign-in through the
  token-exchange function comes later. It is kept here, in memory only, and never reaches
  Elm: a reload signs out.")

(def taxonomy-repo
  "owner/name of the taxonomy repository: where main is opened from and pull requests are
  opened against. Set at build time with VITE_TAXONOMY_REPO."
  (or (.. js/import.meta -env -VITE_TAXONOMY_REPO) "reepoi/Orange-Button-Taxonomy"))

(def taxonomy-file
  "The file a save commits: the canonical YAML, beside any JSON the repository still holds"
  "Master-OB-OpenAPI.yaml")

(def ^:private read-paths
  "The files a branch is opened from, in order: the YAML, else the JSON it was converted from"
  ["Master-OB-OpenAPI.yaml" "Master-OB-OpenAPI.json"])

(def ^:private session #js {:token nil :login nil})

(defn signed-in [] (.-login session))

(defn- needed-permission
  "What a refused call needs, said as GitHub's token settings name it: the fine-grained
  permission for the kind of call, and the classic scope"
  [method path]
  (let [repo (second (re-find #"^/repos/([^/]+/[^/]+)" path))
        on (if repo (str " on " repo) "")]
    (str (cond
           (.endsWith path "/forks")
           (str "To make a fork, a fine-grained token needs Administration set to Read and write" on
                ", and Contents to Read-only; or make the fork on GitHub first, and give the token access to it.")
           (.includes path "/pulls")
           (str "To open a pull request, a fine-grained token needs Pull requests set to Read and write" on ".")
           (and (not= "GET" method) (or (.includes path "/git/") (.includes path "/contents/")))
           (str "To commit, a fine-grained token needs Contents set to Read and write" on ".")
           :else
           (str "A fine-grained token needs access" on "."))
         " A fine-grained token whose Repository access is \"Public repositories\" can only read: choose"
         " \"Only select repositories\" instead. A classic token needs the public_repo scope."
         " A token's permissions can be changed on GitHub without making a new one; then save again.")))

(defn- message-of
  "What went wrong, from GitHub's answer, in words a person can act on"
  [status body method path]
  (let [said (or (some-> body .-message) "")]
    (cond
      (= 401 status) "GitHub did not accept the token. It may be mistyped, expired or revoked."
      (and (= 403 status) (.includes said "rate limit")) (str "GitHub's rate limit was reached. " said)
      (= 403 status) (str "The token is not allowed to do this (" method " " path ": " said "). "
                          (needed-permission method path))
      (= 404 status) (str "GitHub has nothing at " path ", or the token cannot see it.")
      (= 422 status) (str "GitHub refused it: " said
                          (if-let [errors (some-> body .-errors)]
                            (str " " (.join (.map errors #(or (.-message %) (.-code %) "")) " "))
                            ""))
      :else (str "GitHub answered " status ": " said))))

(defn ^:async request
  "One API call. accept defaults to JSON; the raw media type gives a file's text. A failure
  throws, with :status on the error."
  ([method path] (request method path nil nil))
  ([method path body] (request method path body nil))
  ([method path body accept]
   (let [headers #js {"Accept" (or accept "application/vnd.github+json")
                      "X-GitHub-Api-Version" "2022-11-28"}
         _ (when-let [t (.-token session)] (aset headers "Authorization" (str "Bearer " t)))
         _ (when body (aset headers "Content-Type" "application/json"))
         res (js-await (js/fetch (str "https://api.github.com" path)
                                 #js {:method method :headers headers
                                      :body (when body (js/JSON.stringify body))}))
         text (js-await (.text res))]
     (if (.-ok res)
       (if (and accept (not (.includes accept "json"))) text (when (seq text) (js/JSON.parse text)))
       (let [parsed (try (js/JSON.parse text) (catch :default _ nil))
             e (js/Error. (message-of (.-status res) parsed method path))]
         (aset e "status" (.-status res))
         (throw e))))))

(defn ^:async sign-in!
  "Checks a token by asking whose it is, and keeps it if GitHub accepts it"
  [token]
  (aset session "token" (.trim token))
  (try
    (let [user (js-await (request "GET" "/user"))]
      (aset session "login" (.-login user))
      {:login (.-login user) :name (or (.-name user) "")})
    (catch :default e
      (aset session "token" nil)
      (aset session "login" nil)
      (throw e))))

(defn sign-out! []
  (aset session "token" nil)
  (aset session "login" nil))

(defn- enc [ref] (.join (.map (.split ref "/") js/encodeURIComponent) "/"))

(defn ^:async open-text
  "The taxonomy at a branch, tag or commit: {:text :sha :path}. The ref is resolved to its
  commit first, so the text and the commit a save builds on agree."
  [owner repo ref]
  (let [base (str "/repos/" owner "/" repo)
        sha (.trim (js-await (request "GET" (str base "/commits/" (enc ref)) nil "application/vnd.github.sha")))]
    (loop [paths read-paths]
      (if (empty? paths)
        (throw (js/Error. (str owner "/" repo " has no " (.join read-paths " or ") " at " ref ".")))
        (let [path (first paths)
              text (try (js-await (request "GET" (str base "/contents/" path "?ref=" sha) nil "application/vnd.github.raw"))
                        (catch :default e (if (= 404 (.-status e)) nil (throw e))))]
          (if text
            {:text text :sha sha :path path}
            (recur (rest paths))))))))

(defn ^:async forks
  "The taxonomy repository's forks, for the start screen's suggestions: [{:owner :repo
  :defaultBranch}], by owner. One call a page, a hundred forks to a page, at most three pages."
  []
  (loop [page 1 out #js []]
    (let [got (js-await (request "GET" (str "/repos/" taxonomy-repo "/forks?per_page=100&page=" page)))]
      (doseq [f got]
        (.push out {:owner (.. f -owner -login) :repo (.-name f) :defaultBranch (.-default_branch f)}))
      (if (and (= 100 (.-length got)) (< page 3))
        (recur (inc page) out)
        (vec (sort-by #(.toLowerCase (:owner %)) out))))))

(defn ^:async refs
  "A repository's branches, its default branch first, and its tags, for the start screen's
  suggestions: the first hundred of each"
  [owner repo]
  (let [base (str "/repos/" owner "/" repo)
        info (js-await (request "GET" base))
        default (.-default_branch info)
        branches (mapv #(.-name %) (js-await (request "GET" (str base "/branches?per_page=100"))))
        tags (mapv #(.-name %) (js-await (request "GET" (str base "/tags?per_page=100"))))]
    {:branches (vec (cons default (remove #(= default %) branches)))
     :tags tags}))

(defn- sleep [ms] (js/Promise. (fn [resolve] (js/setTimeout resolve ms))))

(defn ^:async fork-of
  "The signed-in user's fork of the taxonomy repository, made if there is none. GitHub makes
  a fork in the background, so this waits until it answers."
  [login]
  (let [[_ name] (.split taxonomy-repo "/")
        mine (str login "/" name)
        existing (try (js-await (request "GET" (str "/repos/" mine)))
                      (catch :default e (if (= 404 (.-status e)) nil (throw e))))]
    (cond
      (nil? existing)
      (do (js-await (request "POST" (str "/repos/" taxonomy-repo "/forks") #js {:default_branch_only true}))
          (loop [tries 0]
            (js-await (sleep 2000))
            (let [r (try (js-await (request "GET" (str "/repos/" mine))) (catch :default _ nil))]
              (cond r mine
                    (< tries 15) (recur (inc tries))
                    :else (throw (js/Error. (str "GitHub is still making the fork " mine "; save again in a minute.")))))))

      (= taxonomy-repo (some-> existing .-parent .-full_name)) mine

      :else (throw (js/Error. (str mine " exists but is not a fork of " taxonomy-repo "."))))))

(defn ^:async save!
  "Commits text as the taxonomy file on a new branch and opens a pull request against the
  taxonomy repository's default branch (design doc, GitHub integration, Save as a pull
  request). Someone with write access saves to a branch there; anyone else to their fork.
  from is the workspace's own commit {:repo :sha} when it was opened from GitHub: the branch
  starts there, so the commit changes only what the workspace changed. Otherwise it starts
  from the default branch as it is now."
  [{:keys [text branch title body from]}]
  (let [login (or (.-login session) (throw (js/Error. "Sign in to GitHub to save.")))
        taxo (js-await (request "GET" (str "/repos/" taxonomy-repo)))
        default (.-default_branch taxo)
        target (if (some-> taxo .-permissions .-push) taxonomy-repo (js-await (fork-of login)))
        base-sha (if (and from (contains? #{taxonomy-repo target} (:repo from)))
                   (:sha from)
                   (.trim (js-await (request "GET" (str "/repos/" taxonomy-repo "/commits/" (enc default)) nil
                                             "application/vnd.github.sha"))))
        git (str "/repos/" target "/git")
        base-commit (js-await (request "GET" (str git "/commits/" base-sha)))
        blob (js-await (request "POST" (str git "/blobs") #js {:content text :encoding "utf-8"}))
        tree (js-await (request "POST" (str git "/trees")
                                #js {:base_tree (.. base-commit -tree -sha)
                                     :tree #js [#js {:path taxonomy-file :mode "100644" :type "blob" :sha (.-sha blob)}]}))
        commit (js-await (request "POST" (str git "/commits")
                                  #js {:message title :tree (.-sha tree) :parents #js [base-sha]}))
        _ (try (js-await (request "POST" (str git "/refs") #js {:ref (str "refs/heads/" branch) :sha (.-sha commit)}))
               (catch :default e
                 (throw (if (= 422 (.-status e))
                          (js/Error. (str "A branch named " branch " already exists in " target ". Choose another name."))
                          e))))
        pull (js-await (request "POST" (str "/repos/" taxonomy-repo "/pulls")
                                #js {:title title :body body :base default
                                     :head (if (= target taxonomy-repo) branch (str login ":" branch))
                                     :maintainer_can_modify true}))]
    {:url (.-html_url pull) :number (.-number pull) :repo target :branch branch}))
