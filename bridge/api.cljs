(ns api
  "One call to GitHub's REST API, which accepts requests from any origin (design doc, GitHub
  integration), and its failures in words a person can act on")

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
  "What went wrong, from GitHub's answer. kind is the session's, as who can mend it depends on it."
  [kind status body method path]
  (let [said (or (some-> body .-message) "")
        shared (= "shared" kind)]
    (cond
      (= 401 status) (if shared
                       "GitHub no longer accepts this sign-in. Sign out, then sign in again."
                       "GitHub did not accept the token. It may be mistyped, expired or revoked.")
      (and (= 403 status) (.includes said "rate limit")) (str "GitHub's rate limit was reached. " said)
      (and (= 403 status) shared)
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

(defn ^:async call
  "GitHub's answer to one call, made with a session's token if it has one (see session.cljs).
  accept defaults to JSON; the raw media type gives a file's text. A failure throws, with
  :status on the error."
  [{:keys [kind token]} method path body accept]
  (let [headers #js {"Accept" (or accept "application/vnd.github+json")
                     "X-GitHub-Api-Version" "2022-11-28"}
        _ (when token (aset headers "Authorization" (str "Bearer " token)))
        _ (when body (aset headers "Content-Type" "application/json"))
        res (js-await (js/fetch (str "https://api.github.com" path)
                                #js {:method method :headers headers
                                     :body (when body (js/JSON.stringify body))}))
        text (js-await (.text res))]
    (if (.-ok res)
      (if (and accept (not (.includes accept "json"))) text (when (seq text) (js/JSON.parse text)))
      (let [parsed (try (js/JSON.parse text) (catch :default _ nil))
            e (js/Error. (message-of kind (.-status res) parsed method path))]
        (aset e "status" (.-status res))
        (throw e)))))
