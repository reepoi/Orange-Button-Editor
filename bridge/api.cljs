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

(defn ^:async answer
  "{:ok :status :text} of what answers a request. None within two minutes throws late, as what
  waits for an answer, such as signing out, would otherwise wait for good."
  [url options late]
  (try
    (let [res (js-await (js/fetch url (js/Object.assign #js {:signal (js/AbortSignal.timeout 120000)} options)))]
      {:ok (.-ok res) :status (.-status res) :text (js-await (.text res))})
    (catch :default e
      (throw (if (= "TimeoutError" (.-name e)) (js/Error. late) e)))))

(defn ^:async call
  "GitHub's answer to one call, made with token unless it is nil.
  accept defaults to JSON; the raw media type gives a file's text. A failure throws, with
  :status on the error."
  [token method path body accept]
  (let [headers #js {"Accept" (or accept "application/vnd.github+json")
                     "X-GitHub-Api-Version" "2022-11-28"}
        _ (when token (aset headers "Authorization" (str "Bearer " token)))
        _ (when body (aset headers "Content-Type" "application/json"))
        {:keys [ok status text]}
        (js-await (answer (str "https://api.github.com" path)
                          #js {:method method :headers headers
                               ;; GitHub lets an answer be kept for a minute, in which a
                               ;; pull request may be merged: ask whether it still holds
                               :cache "no-cache"
                               :body (when body (js/JSON.stringify body))}
                          (str "GitHub did not answer within two minutes."
                               (when-not (= "GET" method)
                                 " It may have done what was asked all the same: look there before trying again."))))]
    (if ok
      (if (and accept (not (.includes accept "json"))) text (when (seq text) (js/JSON.parse text)))
      (let [parsed (try (js/JSON.parse text) (catch :default _ nil))
            e (js/Error. (message-of status parsed method path))]
        (aset e "status" status)
        (throw e)))))
