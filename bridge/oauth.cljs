(ns oauth
  "Signing in with GitHub in a popup, and renewing the sign-in (design doc, Deployment). The
  function in auth/ holds the app's secret and trades codes for tokens. The browser's tabs share
  one sign-in over a BroadcastChannel: renewing it cancels the token before, for all of them.")

(def client-id
  "The OAuth app's client ID, set at build time with VITE_GITHUB_CLIENT_ID. Without one, as in
  development, only a pasted token signs in."
  (or (.. js/import.meta -env -VITE_GITHUB_CLIENT_ID) nil))

(def callback-path "/auth/callback")

;; ---- What the tabs share

(def ^:private flag
  "In localStorage: that someone has signed in, and no secret. Without it, no renewal is tried."
  "ob-editor.signed-in")

(defn flagged? [] (try (some? (js/localStorage.getItem flag)) (catch :default _ true)))

(defn set-flag! [on]
  (try (if on (js/localStorage.setItem flag "yes") (js/localStorage.removeItem flag))
       (catch :default _ nil)))

(def ^:private channel (atom nil))
(def ^:private listeners (atom []))

(defn listen!
  "Calls f with each message from another tab, until the function this returns is called"
  [f]
  (when-not @channel
    (reset! channel (js/BroadcastChannel. "ob-editor.sign-in"))
    (.addEventListener @channel "message" (fn [e] (doseq [f @listeners] (f (.-data e))))))
  (swap! listeners conj f)
  (fn [] (swap! listeners (fn [fs] (filterv #(not (identical? f %)) fs)))))

(defn tell! [message]
  (when-not @channel (listen! (fn [_] nil)))
  (.postMessage @channel message))

(defn alone
  "Runs f while no other tab renews or ends the sign-in"
  [f]
  (js/navigator.locks.request "ob-editor.sign-in" f))

(defn ask-tabs
  "The sign-in another tab holds, when it is not the one with the token stale; nil when none
  answers soon"
  [stale]
  (js/Promise.
   (fn [resolve]
     (let [stop (atom nil)
           done (fn [x] (@stop) (resolve x))]
       (reset! stop (listen! (fn [m] (when (and (= "token" (.-type m)) (not= stale (.-token m))) (done m)))))
       (tell! #js {:type "want"})
       (js/setTimeout #(done nil) 300)))))

;; ---- The function in auth/

(defn- ^:async sha256 [text]
  (js/Uint8Array. (js-await (js/crypto.subtle.digest "SHA-256" (.encode (js/TextEncoder.) text)))))

(defn- hex [bytes] (.join (.map (js/Array.from bytes) #(.padStart (.toString % 16) 2 "0")) ""))

(defn- base64url [bytes]
  (-> (js/btoa (.apply js/String.fromCharCode nil bytes))
      (.replaceAll "+" "-") (.replaceAll "/" "_") (.replaceAll "=" "")))

(defn ^:async post
  "What the function answers. A failure throws, with its code as :code on the error."
  [path body]
  (let [text (js/JSON.stringify body)
        res (js-await (js/fetch path #js {:method "POST"
                                          ;; CloudFront signs the request to the function, and needs the body's hash to
                                          :headers #js {"Content-Type" "application/json"
                                                        "x-amz-content-sha256" (hex (js-await (sha256 text)))}
                                          :body text}))
        got (try (js-await (.json res)) (catch :default _ nil))]
    (if (and (.-ok res) got)
      got
      (let [e (js/Error. (or (some-> got .-message) "Sign-in is not working right now. Try again in a minute."))]
        (aset e "code" (some-> got .-error))
        (throw e)))))

;; ---- The popup

(def ^:private attempt
  "The sign-in under way: {:state :verifier :promise :resolve :reject}"
  (atom nil))

(defn- random [] (base64url (js/crypto.getRandomValues (js/Uint8Array. 32))))

(defn- finish! [how value]
  (let [a @attempt]
    (reset! attempt nil)
    ((get a how) value)))

(defn- ^:async called-back
  "The popup is back from GitHub. A message for another tab's sign-in has another state."
  [m]
  (when (and @attempt (= "callback" (.-type m)) (= (:state @attempt) (.-state m)))
    (let [{:keys [verifier]} @attempt]
      (cond
        (.-code m)
        (do (swap! attempt assoc :state nil) ; a code is used once
            (try (finish! :resolve (js-await (post "/auth/token" #js {:code (.-code m) :verifier verifier})))
                 (catch :default e (finish! :reject e))))

        (= "access_denied" (.-error m)) (finish! :reject (js/Error. "The sign-in was cancelled on GitHub."))
        :else (finish! :reject (js/Error. (str "GitHub refused the sign-in (" (.-error m) ").")))))))

(def ^:private listening (atom false))

(defn sign-in!
  "Opens GitHub's sign-in in a popup, and gives the function's answer. The popup opens at once,
  as a browser allows one only in answer to a click. Called again, when the popup was closed or
  lost, it opens another for the same sign-in. GitHub's pages cut a popup off from the tab that
  opened it, so that it was closed cannot be seen from here."
  []
  (let [popup (or (js/window.open "" "ob-editor-sign-in" "popup,width=600,height=760")
                  (throw (js/Error. "The browser blocked the GitHub window. Allow pop-ups for this site, then try again.")))
        state (random)
        verifier (random)]
    (when-not @listening
      (reset! listening true)
      (listen! called-back))
    (when-not @attempt
      (let [a {}]
        (assoc! a :promise (js/Promise. (fn [resolve reject] (assoc! a :resolve resolve :reject reject))))
        (reset! attempt a)))
    (swap! attempt assoc :state state :verifier verifier)
    (.then (sha256 verifier)
           (fn [challenge]
             (set! (.-location popup)
                   (str "https://github.com/login/oauth/authorize?"
                        (js/URLSearchParams.
                         #js {:client_id client-id
                              :redirect_uri (str js/location.origin callback-path)
                              :scope "public_repo"
                              :state state
                              :code_challenge (base64url challenge)
                              :code_challenge_method "S256"})))))
    (:promise @attempt)))

(defn finish-popup!
  "In the popup, back from GitHub: hands the code to the editor's tab, and closes"
  []
  (let [params (js/URLSearchParams. js/location.search)]
    (js/history.replaceState nil "" callback-path)
    (tell! #js {:type "callback" :state (.get params "state") :code (.get params "code") :error (.get params "error")})
    (set! (.-textContent js/document.body) "You can close this window and go back to the editor.")
    (js/setTimeout #(js/window.close) 100)))
