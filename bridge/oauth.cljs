(ns oauth
  "Signing in with GitHub in a popup, and renewing the sign-in (design doc, Deployment). The
  function in auth/ holds the app's secret and trades codes for tokens. The browser's tabs share
  one sign-in over a BroadcastChannel: renewing it cancels the token before, for all of them."
  (:require [api :as api]))

(def client-id
  "The OAuth app's client ID, set at build time with VITE_GITHUB_CLIENT_ID. Without one, as in
  development, no one can sign in."
  (or (.. js/import.meta -env -VITE_GITHUB_CLIENT_ID) nil))

(def callback-path "/auth/callback")

;; ---- What the tabs share

(def ^:private flag
  "In localStorage: the ID of the browser's sign-in, made up here, and no secret. Without it, no
  renewal is tried."
  "ob-editor.signed-in")

(defn current
  "The ID of the browser's sign-in; nil when there is none, \"unknown\" when that cannot be read"
  []
  (try (js/localStorage.getItem flag) (catch :default _ "unknown")))

(defn set-current! [id]
  (try (if id (js/localStorage.setItem flag id) (js/localStorage.removeItem flag))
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

;; A lock of its own, as what keeps the account may have to renew the sign-in meanwhile. What
;; needs both takes this one first.
(def ^:private account "ob-editor.account")

(defn keeping-account
  "Runs f while no tab signs in or out. Any number can at once."
  [f]
  (js/navigator.locks.request account #js {:mode "shared"} f))

(defn changing-account
  "Runs f once nothing keeps the account, in any tab; what would keep it then waits for f"
  [f]
  (js/navigator.locks.request account f))

(defn- next-message
  "The next message from another tab that wanted? holds for; nil when there is none within ms,
  if that is given"
  [wanted? ms]
  (js/Promise.
   (fn [resolve]
     (let [stop (atom nil)
           done (fn [m] (@stop) (resolve m))]
       (reset! stop (listen! (fn [m] (when (wanted? m) (done m)))))
       (when ms (js/setTimeout #(done nil) ms))))))

(defn ask-tabs
  "The sign-in another tab holds, when it is not the one with the token stale; nil when none
  answers soon"
  [stale]
  (let [answer (next-message #(and (= "token" (.-type %)) (not= stale (.-token %))) 300)]
    (tell! #js {:type "want"})
    answer))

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
        res (js-await (api/answer path
                                  #js {:method "POST"
                                       ;; CloudFront signs the request to the function, and needs the body's hash to
                                       :headers #js {"Content-Type" "application/json"
                                                     "x-amz-content-sha256" (hex (js-await (sha256 text)))}
                                       :body text}
                                  "Sign-in did not answer within two minutes. Try again."))
        got (try (js/JSON.parse (:text res)) (catch :default _ nil))]
    (if (and (:ok res) got)
      got
      (let [e (js/Error. (or (some-> got .-message) "Sign-in is not working right now. Try again in a minute."))]
        (aset e "code" (some-> got .-error))
        (throw e)))))

;; ---- The popup

(defn random [] (base64url (js/crypto.getRandomValues (js/Uint8Array. 32))))

(defn ^:async ask-code!
  "Opens GitHub's sign-in in a popup, and gives what post trades for a token once the popup
  is back with a code: {:code :verifier}. The popup opens at once, as a browser allows one only in answer to a click.
  GitHub's pages cut a popup off from the tab that opened it, so that it was closed cannot be
  seen from here: this then waits for good, and the person asks again."
  []
  (let [popup (or (js/window.open "" "ob-editor-sign-in" "popup,width=600,height=760")
                  (throw (js/Error. "The browser blocked the GitHub window. Allow pop-ups for this site, then try again.")))
        state (random) ; tells this sign-in's code from any other
        verifier (random)
        back (next-message #(and (= "callback" (.-type %)) (= state (.-state %))) nil)
        challenge (base64url (js-await (sha256 verifier)))]
    (set! (.-location popup)
          (str "https://github.com/login/oauth/authorize?"
               (js/URLSearchParams.
                #js {:client_id client-id
                     :redirect_uri (str js/location.origin callback-path)
                     :scope "public_repo"
                     :state state
                     :code_challenge challenge
                     :code_challenge_method "S256"})))
    (let [m (js-await back)]
      (cond
        (.-code m) #js {:code (.-code m) :verifier verifier}
        (= "access_denied" (.-error m)) (throw (js/Error. "The sign-in was cancelled on GitHub."))
        :else (throw (js/Error. (str "GitHub refused the sign-in (" (.-error m) ").")))))))

(defn finish-popup!
  "In the popup, back from GitHub: hands the code to the editor's tab, and closes"
  []
  (let [params (js/URLSearchParams. js/location.search)]
    (js/history.replaceState nil "" callback-path)
    (tell! #js {:type "callback" :state (.get params "state") :code (.get params "code") :error (.get params "error")})
    (set! (.-textContent js/document.body) "You can close this window and go back to the editor.")
    (js/setTimeout #(js/window.close) 100)))
