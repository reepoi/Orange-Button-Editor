(ns api
  "One call to GitHub's REST API, which accepts requests from any origin (design doc, GitHub
  integration), and its failures in words a person can act on")

(defn- message-of
  "What went wrong, from GitHub's answer"
  [status body method path]
  (let [said (or (some-> body .-message) "")]
    (cond
      (= 401 status) "GitHub no longer accepts this sign-in. Sign out, then sign in again."
      (and (= 403 status) (.includes said "rate limit")) (str "GitHub's rate limit was reached. " said)
      (= 403 status) (str "GitHub did not allow this (" method " " path ": " said "). If the repository belongs to an"
                          " organization, one of its owners may have to approve the editor first.")
      (= 404 status) (str "GitHub has nothing at " path ", or you have no access to it.")
      (= 405 status) (str "GitHub would not merge it: " said)
      (= 409 status) (str "GitHub refused it: " said " Someone may have pushed to the branch since it was opened.")
      (= 422 status) (str "GitHub refused it: " said
                          (if-let [errors (some-> body .-errors)]
                            (str " " (.join (.map errors #(or (.-message %) (.-code %) "")) " "))
                            ""))
      :else (str "GitHub answered " status ": " said))))

(defn ^:async call
  "GitHub's answer to one call, made with token unless it is nil.
  accept defaults to JSON; the raw media type gives a file's text. A failure throws, with
  :status on the error."
  [token method path body accept]
  (let [headers #js {"Accept" (or accept "application/vnd.github+json")
                     "X-GitHub-Api-Version" "2022-11-28"}
        _ (when token (aset headers "Authorization" (str "Bearer " token)))
        _ (when body (aset headers "Content-Type" "application/json"))
        res (js-await (js/fetch (str "https://api.github.com" path)
                                #js {:method method :headers headers
                                     ;; GitHub lets an answer be kept for a minute, in which a
                                     ;; pull request may be merged: ask whether it still holds
                                     :cache "no-cache"
                                     :body (when body (js/JSON.stringify body))}))
        text (js-await (.text res))]
    (if (.-ok res)
      (if (and accept (not (.includes accept "json"))) text (when (seq text) (js/JSON.parse text)))
      (let [parsed (try (js/JSON.parse text) (catch :default _ nil))
            e (js/Error. (message-of (.-status res) parsed method path))]
        (aset e "status" (.-status res))
        (throw e)))))
