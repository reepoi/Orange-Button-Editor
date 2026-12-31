(ns github
  "GitHub, through its REST API, which accepts requests from any origin (design doc, GitHub
  integration). The token comes from signing in with GitHub (oauth.cljs) or is a pasted personal
  access token. It is kept here and in the tab's sessionStorage, so a reload stays signed in. A
  pasted one stays in its tab; the other is shared with the browser's other tabs, and renewed
  before it expires. It never reaches Elm."
  (:require [oauth :as oauth]))

(def taxonomy-repo
  "owner/name of the taxonomy repository: where main is opened from, pull requests are listed
  from and opened against. Set at build time with VITE_TAXONOMY_REPO."
  (or (.. js/import.meta -env -VITE_TAXONOMY_REPO) "reepoi/Orange-Button-Taxonomy"))

(def taxonomy-file
  "The file a save commits: the canonical YAML, beside any JSON the repository still holds"
  "Master-OB-OpenAPI.yaml")

(def ^:private read-paths
  "The files a branch is opened from, in order: the YAML, else the JSON it was converted from"
  ["Master-OB-OpenAPI.yaml" "Master-OB-OpenAPI.json"])

(def ^:private stored
  "Where the session is kept across reloads: this tab's sessionStorage, which closing the tab clears"
  "ob-editor.github")

(def ^:private session
  ;; .-oauth is whether it is a shared sign-in, .-expiresAt when its token ends, in ms or nil
  (or (try (when-let [s (js/sessionStorage.getItem stored)]
             (let [s (js/JSON.parse s)] (when (.-token s) s)))
           (catch :default _ nil))
      #js {:token nil :login nil :name nil}))

(defn- keep! []
  (try (if (.-token session)
         (js/sessionStorage.setItem stored (js/JSON.stringify session))
         (js/sessionStorage.removeItem stored))
       (catch :default _ nil)))

(defn signed-in [] (.-login session))

(defn user
  "Who is signed in, as Elm takes it at start: kept from before a reload, or nil"
  []
  (when (.-login session) #js {:login (.-login session) :name (or (.-name session) "")}))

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
           (.endsWith path "/merge")
           (str "To merge, a fine-grained token needs Contents and Pull requests set to Read and write" on ".")
           (.endsWith path "/reviews")
           (str "To review, a fine-grained token needs Pull requests set to Read and write" on ".")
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
      (= 401 status) (if (.-oauth session)
                       "GitHub no longer accepts this sign-in. Sign out, then sign in again."
                       "GitHub did not accept the token. It may be mistyped, expired or revoked.")
      (and (= 403 status) (.includes said "rate limit")) (str "GitHub's rate limit was reached. " said)
      (and (= 403 status) (.-oauth session))
      (str "GitHub did not allow this (" method " " path ": " said "). If the repository belongs to an"
           " organization, one of its owners may have to approve the editor first.")
      (= 403 status) (str "The token is not allowed to do this (" method " " path ": " said "). "
                          (needed-permission method path))
      (= 404 status) (str "GitHub has nothing at " path ", or the token cannot see it.")
      (= 405 status) (str "GitHub would not merge it: " said)
      (= 409 status) (str "GitHub refused it: " said " Someone may have pushed to the branch since it was opened.")
      (= 422 status) (str "GitHub refused it: " said
                          (if-let [errors (some-> body .-errors)]
                            (str " " (.join (.map errors #(or (.-message %) (.-code %) "")) " "))
                            ""))
      :else (str "GitHub answered " status ": " said))))

(declare renew!)

(defn- expiring? []
  (and (.-oauth session) (.-expiresAt session) (< (- (.-expiresAt session) (js/Date.now)) 300000)))

(defn- ^:async send!
  "GitHub's response to one call. A shared sign-in is renewed when its token is about to expire,
  or when GitHub refuses it, as another tab's renewal may have cancelled it; then the call is
  made once more."
  [url options]
  (let [call (fn []
               (let [headers (js/Object.assign #js {} (.-headers options))]
                 (when-let [t (.-token session)] (aset headers "Authorization" (str "Bearer " t)))
                 (js/fetch url (js/Object.assign #js {} options #js {:headers headers}))))]
    (when (expiring?) (js-await (renew! (.-token session))))
    (let [used (.-token session)
          res (js-await (call))]
      (if (and (= 401 (.-status res)) used (.-oauth session))
        (do (when (= used (.-token session)) (js-await (renew! used)))
            (js-await (call)))
        res))))

(defn ^:async request
  "One API call. accept defaults to JSON; the raw media type gives a file's text. A failure
  throws, with :status on the error."
  ([method path] (request method path nil nil))
  ([method path body] (request method path body nil))
  ([method path body accept]
   (let [headers #js {"Accept" (or accept "application/vnd.github+json")
                      "X-GitHub-Api-Version" "2022-11-28"}
         _ (when body (aset headers "Content-Type" "application/json"))
         res (js-await (send! (str "https://api.github.com" path)
                               #js {:method method :headers headers
                                    :body (when body (js/JSON.stringify body))}))
         text (js-await (.text res))]
     (if (.-ok res)
       (if (and accept (not (.includes accept "json"))) text (when (seq text) (js/JSON.parse text)))
       (let [parsed (try (js/JSON.parse text) (catch :default _ nil))
             e (js/Error. (message-of (.-status res) parsed method path))]
         (aset e "status" (.-status res))
         (throw e))))))

(defn- set-session! [fields]
  (doseq [k ["token" "login" "name" "oauth" "expiresAt"]] (aset session k (or (aget fields k) nil)))
  (keep!))

(def ^:private changed
  "Told who is signed in, or nil, when that changes other than in answer to Elm"
  (atom (fn [_] nil)))

(defn- shared [] #js {:type "token" :token (.-token session) :expiresAt (.-expiresAt session)
                      :login (.-login session) :name (.-name session)})

(defn- take-shared!
  "Takes up the sign-in another tab sent"
  [m]
  (let [before (.-login session)]
    (set-session! #js {:token (.-token m) :login (.-login m) :name (.-name m) :oauth true :expiresAt (.-expiresAt m)})
    (when (not= before (.-login m)) (@changed (user)))))

(defn- ^:async take-new!
  "Takes up a token from the function in auth/, once GitHub has said whose it is, and shares it"
  [got]
  (let [token (.-token got)
        res (js-await (js/fetch "https://api.github.com/user"
                                #js {:headers #js {"Accept" "application/vnd.github+json" "Authorization" (str "Bearer " token)}}))
        who (when (.-ok res) (js-await (.json res)))
        ;; a renewed token is kept whatever GitHub says of it, as the one before no longer works
        login (or (some-> who .-login) (.-login session)
                  (throw (js/Error. "GitHub did not say who signed in. Try again in a minute.")))]
    (set-session! #js {:token token :login login :name (or (some-> who .-name) (.-name session) "") :oauth true
                       :expiresAt (when (.-expiresIn got) (+ (js/Date.now) (* 1000 (.-expiresIn got))))})
    (oauth/set-flag! true)
    (oauth/tell! (shared))))

(defn- end! []
  (set-session! #js {}))

(defn- renew!
  "A newer token than stale for the shared sign-in: another tab's, else a new one"
  [stale]
  (oauth/alone
   ^:async (fn []
     ;; it may have come, or the sign-in ended, while this waited for its turn
     (when (= stale (.-token session))
       (if-let [theirs (when (oauth/flagged?) (js-await (oauth/ask-tabs stale)))]
         (take-shared! theirs)
         (try
           (when-not (oauth/flagged?)
             (throw (js/Object.assign (js/Error. "The GitHub sign-in has ended. Sign in again.") #js {:code "signed_out"})))
           (let [before (.-login session)]
             (js-await (take-new! (js-await (oauth/post "/auth/refresh" #js {}))))
             (when (not= before (.-login session)) (@changed (user))))
           (catch :default e
             (when (= "signed_out" (.-code e))
               (end!)
               (oauth/set-flag! false)
               (oauth/tell! #js {:type "signed-out"})
               (@changed nil))
             (throw e))))))))

(defn- heard
  "A message from another tab. A pasted token is this tab's own, and is neither sent nor replaced."
  [m]
  (let [own (and (.-token session) (not (.-oauth session)))]
    (case (.-type m)
      "want" (when (and (.-oauth session) (.-login session) (not (expiring?))) (oauth/tell! (shared)))
      ;; never an older token than the one here, which its renewal ended
      "token" (when-not (or own (< (or (.-expiresAt m) js/Infinity) (or (.-expiresAt session) 0))) (take-shared! m))
      "signed-out" (when (.-oauth session) (end!) (@changed nil))
      nil)))

(defn start!
  "Joins the sign-in the browser's tabs share, if there is one. on-change is told who is signed
  in, or nil, when another tab or an ended sign-in changes that."
  [on-change]
  (reset! changed on-change)
  (when oauth/client-id
    (oauth/listen! heard)
    (when (and (nil? (.-token session)) (oauth/flagged?))
      ;; no one asked for this, so its failure is not shown
      (.catch (renew! nil) (fn [_] nil)))))

(defn ^:async sign-in-with-github! []
  (js-await (take-new! (js-await (oauth/sign-in!))))
  {:login (.-login session) :name (.-name session)})

(defn ^:async sign-out!
  "Forgets the token here, and a shared sign-in in every tab and in the cookie"
  []
  (let [shared? (.-oauth session)]
    (end!)
    (when shared?
      (oauth/set-flag! false)
      (oauth/tell! #js {:type "signed-out"})
      (js-await (oauth/alone #(oauth/post "/auth/signout" #js {}))))))

(defn ^:async sign-in!
  "Checks a token by asking whose it is, and keeps it if GitHub accepts it"
  [token]
  (set-session! #js {:token (.trim token)})
  (try
    (let [user (js-await (request "GET" "/user"))]
      (aset session "login" (.-login user))
      (aset session "name" (or (.-name user) ""))
      (keep!)
      {:login (.-login user) :name (or (.-name user) "")})
    (catch :default e
      (end!)
      (throw e))))

(defn- sleep [ms] (js/Promise. (fn [resolve] (js/setTimeout resolve ms))))

(defn- enc [ref] (.join (.map (.split ref "/") js/encodeURIComponent) "/"))

(defn- not-found [e] (if (= 404 (.-status e)) nil (throw e)))

(defn ^:async read-at
  "{:text :path} of the taxonomy at a commit: the YAML, else the JSON it was converted from;
  nil when there is neither"
  [repo sha]
  (loop [paths read-paths]
    (when (seq paths)
      (let [path (first paths)
            text (try (js-await (request "GET" (str "/repos/" repo "/contents/" path "?ref=" sha) nil "application/vnd.github.raw"))
                      (catch :default e (not-found e)))]
        (if text {:text text :path path} (recur (rest paths)))))))

(defn ^:async yaml-at
  "The taxonomy file's text at a commit; nil when there is none, as before the YAML conversion"
  [repo sha]
  (let [found (js-await (read-at repo sha))]
    (when (= taxonomy-file (:path found)) (:text found))))

(defn ^:async open-text
  "The taxonomy at a branch, tag or commit: {:text :sha :path :branch}. The ref is resolved to
  its commit first, so the text and the commit a save builds on agree. :branch is the ref when
  it names a branch, which a save can then commit to, and :default whether it is the taxonomy
  repository's default branch, which changes only through pull requests."
  [owner repo ref]
  (let [full (str owner "/" repo)
        base (str "/repos/" full)
        branch (try (js-await (request "GET" (str base "/branches/" (enc ref))))
                    (catch :default e (not-found e)))
        sha (if branch
              (.. branch -commit -sha)
              (.trim (js-await (request "GET" (str base "/commits/" (enc ref)) nil "application/vnd.github.sha"))))
        found (js-await (read-at full sha))]
    (when-not found
      (throw (js/Error. (str full " has no " (.join read-paths " or ") " at " ref "."))))
    (assoc found :sha sha :branch (when branch ref)
           :default (and (some? branch) (= full taxonomy-repo)
                         (= ref (.-default_branch (js-await (request "GET" base))))))))

(defn- pull-info
  "What the pull request bar shows, from GitHub's pull request and, when signed in, whether
  the person can push to its repository"
  [repo pr can-push]
  {:repo repo
   :number (.-number pr)
   :title (.-title pr)
   :url (.-html_url pr)
   :author (or (some-> pr .-user .-login) "")
   :state (cond (.-merged pr) "merged" (= "closed" (.-state pr)) "closed" (.-draft pr) "draft" :else "open")
   :mergeable (.-mergeable pr)
   :mergeableState (or (.-mergeable_state pr) "")
   :canMerge (boolean can-push)
   :baseRef (.. pr -base -ref)
   :headRepo (or (some-> pr .-head .-repo .-full_name) "")
   :headRef (.. pr -head -ref)
   :headSha (.. pr -head -sha)})

(defn ^:async can-push? [repo]
  (when (.-login session)
    (boolean (some-> (js-await (request "GET" (str "/repos/" repo))) .-permissions .-push))))

(defn ^:async pull
  "The pull request bar's facts about pull request number in repo. GitHub works out whether
  it can be merged in the background, so when it has not yet this asks once more."
  [repo number]
  (let [path (str "/repos/" repo "/pulls/" number)
        pr (js-await (request "GET" path))
        pr (if (and (nil? (.-mergeable pr)) (= "open" (.-state pr)))
             (do (js-await (sleep 1500)) (js-await (request "GET" path)))
             pr)]
    (pull-info repo pr (js-await (can-push? repo)))))

(defn ^:async merge-base
  "The commit a branch left base-ref of repo at, and the taxonomy there ({:sha :text}, :text nil
  when that commit holds no taxonomy). It is what a pull request's changes are measured from."
  [repo base-ref head]
  (let [cmp (js-await (request "GET" (str "/repos/" repo "/compare/" (enc base-ref) "..." head)))
        sha (.. cmp -merge_base_commit -sha)]
    {:sha sha :text (:text (js-await (read-at repo sha)))}))

(defn ^:async open-pull
  "Pull request number of owner/repo, to open as a workspace: its head's taxonomy {:text :sha
  :path}, the taxonomy at the commit its branch left the base at (:baseText, nil when there is
  none), the branch a save commits to and the bar's facts"
  [owner repo number]
  (let [full (str owner "/" repo)
        info (js-await (pull full number))
        head (:headSha info)
        found (or (js-await (read-at full head))
                  (throw (js/Error. (str "Pull request #" number " has no " (.join read-paths " or ") "."))))
        base (js-await (merge-base full (:baseRef info) head))]
    (assoc found :sha head :baseText (:text base) :pull info
           :branch (when (seq (:headRepo info)) {:repo (:headRepo info) :name (:headRef info)}))))

(defn ^:async pulls
  "The taxonomy repository's open pull requests, newest first: the first hundred"
  []
  (mapv (fn [p] {:number (.-number p) :title (.-title p) :author (or (some-> p .-user .-login) "")
                 :head (or (some-> p .-head .-label) "") :draft (boolean (.-draft p))})
        (js-await (request "GET" (str "/repos/" taxonomy-repo "/pulls?state=open&per_page=100")))))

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

(defn ^:async commit-file
  "A commit of text as the taxonomy file on parent in repo, through the Git Data API: a blob,
  a tree on the parent's tree and the commit. Its sha."
  [repo parent text message]
  (let [git (str "/repos/" repo "/git")
        base-commit (js-await (request "GET" (str git "/commits/" parent)))
        blob (js-await (request "POST" (str git "/blobs") #js {:content text :encoding "utf-8"}))
        tree (js-await (request "POST" (str git "/trees")
                                #js {:base_tree (.. base-commit -tree -sha)
                                     :tree #js [#js {:path taxonomy-file :mode "100644" :type "blob" :sha (.-sha blob)}]}))]
    (.-sha (js-await (request "POST" (str git "/commits") #js {:message message :tree (.-sha tree) :parents #js [parent]})))))

(defn- tree-url [repo branch] (str "https://github.com/" repo "/tree/" branch))

(defn- signed-in! []
  (when-not (.-login session) (throw (js/Error. "Sign in to GitHub to save."))))

(defn ^:async commit-onto!
  "Commits text as the taxonomy file on a branch, on top of the commit parent, the one the
  workspace was opened from or last saved as. If the branch has moved on since, GitHub
  refuses, so no one's commits are lost. {:repo :branch :sha :url}"
  [{:keys [repo branch]} parent text message]
  (signed-in!)
  (let [sha (js-await (commit-file repo parent text message))]
    (try (js-await (request "PATCH" (str "/repos/" repo "/git/refs/heads/" (enc branch)) #js {:sha sha :force false}))
         (catch :default e
           (throw (if (= 422 (.-status e))
                    (js/Error. (str branch " in " repo " has commits this workspace does not have. Save to a new branch instead, or open "
                                    branch " again to work on top of them."))
                    e))))
    {:repo repo :branch branch :sha sha :url (tree-url repo branch)}))

(defn ^:async new-branch-start
  "Where a new branch for a workspace goes and starts, {:repo :sha}. Someone with write access
  to the taxonomy repository makes it there, anyone else in their fork. It starts at the
  workspace's own commit when that is in one of the two, so the commit changes only what the
  workspace changed. Otherwise it starts at the taxonomy repository's default branch as it is
  now, named in :main."
  [from]
  (signed-in!)
  (let [taxo (js-await (request "GET" (str "/repos/" taxonomy-repo)))
        target (if (some-> taxo .-permissions .-push) taxonomy-repo (js-await (fork-of (.-login session))))
        main (.-default_branch taxo)]
    (if (and from (contains? #{taxonomy-repo target} (:repo from)))
      {:repo target :sha (:sha from)}
      {:repo target :main main
       :sha (.trim (js-await (request "GET" (str "/repos/" taxonomy-repo "/commits/" (enc main)) nil
                                      "application/vnd.github.sha")))})))

(defn ^:async commit-new!
  "Commits text as the taxonomy file on a new branch from start (see new-branch-start).
  {:repo :branch :sha :url}"
  [{:keys [repo sha]} branch text message]
  (let [sha (js-await (commit-file repo sha text message))]
    (try (js-await (request "POST" (str "/repos/" repo "/git/refs") #js {:ref (str "refs/heads/" branch) :sha sha}))
         (catch :default e
           (throw (if (= 422 (.-status e))
                    (js/Error. (str "A branch named " branch " already exists in " repo ". Choose another name."))
                    e))))
    {:repo repo :branch branch :sha sha :url (tree-url repo branch)}))

(defn ^:async pull-base
  "Where a pull request from branch of repo would go, and what its changes would be measured
  from: the taxonomy repository's default branch, and the merge base with it"
  [repo branch]
  (let [default (.-default_branch (js-await (request "GET" (str "/repos/" taxonomy-repo))))
        head (if (= repo taxonomy-repo) (enc branch) (str (first (.split repo "/")) ":" (enc branch)))]
    (assoc (js-await (merge-base taxonomy-repo default head)) :base default)))

(defn ^:async open-pull!
  "Opens a pull request from branch of repo against base of the taxonomy repository, and
  returns the bar's facts about it"
  [{:keys [repo branch base title body]}]
  (let [pr (js-await (request "POST" (str "/repos/" taxonomy-repo "/pulls")
                              #js {:title title :body body :base base
                                   :head (if (= repo taxonomy-repo) branch (str (first (.split repo "/")) ":" branch))
                                   :maintainer_can_modify true}))]
    (js-await (pull taxonomy-repo (.-number pr)))))

(defn ^:async review!
  "A review of pull request number: APPROVE or REQUEST_CHANGES, with a comment or not. It is of
  sha, the commit the workspace shows: without one GitHub takes the latest, which the
  reviewer may not have seen."
  [repo number sha event body]
  (js-await (request "POST" (str "/repos/" repo "/pulls/" number "/reviews")
                     (if (seq body)
                       #js {:commit_id sha :event event :body body}
                       #js {:commit_id sha :event event})))
  (js-await (pull repo number)))

(defn ^:async merge!
  "Merges pull request number, provided its head is still sha, the commit the workspace
  shows; GitHub enforces branch protection, and its reason is shown when it refuses"
  [repo number sha]
  (js-await (request "PUT" (str "/repos/" repo "/pulls/" number "/merge") #js {:sha sha :merge_method "merge"}))
  (js-await (pull repo number)))
