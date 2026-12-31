(ns session
  "Who is signed in to GitHub, and the calls made as them. A session is one of three:
     {:kind \"out\"}
     {:kind \"pasted\" :token :login :name}             a personal access token, this tab's own
     {:kind \"shared\" :token :login :name :expiresAt}  signed in with GitHub (oauth.cljs), in every
                                                      tab, and renewed before expiresAt (ms, or nil)
  It is kept in the tab's sessionStorage, so a reload stays signed in. The token never reaches Elm."
  (:require [api :as api]
            [oauth :as oauth]))

(def ^:private out {:kind "out"})

(defn- shared? [s] (= "shared" (:kind s)))

;; ---- The session

(def ^:private stored "ob-editor.github")

(def ^:private session
  (atom (or (try (let [s (js/JSON.parse (js/sessionStorage.getItem stored))]
                   (when (contains? #{"pasted" "shared"} (:kind s)) s))
                 (catch :default _ nil))
            out)))

(defn user
  "{:login :name} of who is signed in, or nil: as Elm takes it, so null and never undefined"
  []
  (let [{:keys [login name]} @session]
    (if login {:login login :name name} nil)))

(defn login [] (:login @session))

(defn- answer!
  "Changes the session in answer to Elm, which learns of it from the answer: the user"
  [s]
  (reset! session s)
  (try (if (= out s)
         (js/sessionStorage.removeItem stored)
         (js/sessionStorage.setItem stored (js/JSON.stringify s)))
       (catch :default _ nil))
  (user))

(def ^:private on-change (atom (fn [_] nil)))

(defn- change!
  "Changes the session for any other reason, and tells Elm if someone else is signed in now"
  [s]
  (let [before (login)]
    (answer! s)
    (when (not= before (login)) (@on-change (user)))))

;; ---- The sign-in the tabs share

(defn- share! [s] (oauth/tell! (assoc s :type "token")))

(defn- shared-by
  "The session in another tab's message"
  [{:keys [token login name expiresAt]}]
  {:kind "shared" :token token :login login :name name :expiresAt expiresAt})

(defn- expiring? [{:keys [expiresAt]}]
  (and (some? expiresAt) (< (- expiresAt (js/Date.now)) 300000)))

(defn- ^:async issued
  "The session for a token the function in auth/ has just given, in place of before's"
  [{:keys [token expiresIn]} before]
  (let [s {:kind "shared" :token token :expiresAt (when expiresIn (+ (js/Date.now) (* 1000 expiresIn)))}
        who (try (js-await (api/call s "GET" "/user" nil nil))
                 ;; a renewed token is kept whatever GitHub says of it, as the one before no longer works
                 (catch :default e (if (:login before) before (throw e))))]
    (assoc s :login (:login who) :name (or (:name who) ""))))

(defn- ^:async renewed
  "A newer session than stale: another tab's, else one with a new token"
  [stale]
  (if-not (oauth/flagged?)
    (throw (js/Object.assign (js/Error. "The GitHub sign-in has ended. Sign in again.") #js {:code "signed_out"}))
    (if-let [theirs (js-await (oauth/ask-tabs (:token stale)))]
      (shared-by theirs)
      (js-await (issued (js-await (oauth/post "/auth/refresh" #js {})) stale)))))

(defn- end-shared!
  "Ends the shared sign-in in the other tabs, and for tabs opened later"
  []
  (oauth/set-flag! false)
  (oauth/tell! #js {:type "signed-out"}))

(defn- renew!
  "Puts a newer session in place of stale, unless something else has: another tab's renewal while
  this one waited for its turn, or signing out while it was under way"
  [stale]
  (oauth/alone
   ^:async (fn []
     (when (= (:token stale) (:token @session))
       (try (let [s (js-await (renewed stale))]
              (when (= (:token stale) (:token @session))
                (change! s)
                (share! s)))
            (catch :default e
              (when (= "signed_out" (.-code e))
                (end-shared!)
                (change! out))
              (throw e)))))))

(defn- heard
  "A message from another tab. A pasted token is neither sent nor replaced."
  [m]
  (let [s @session]
    (case (:type m)
      "want" (when (and (shared? s) (not (expiring? s))) (share! s))
      ;; never an older token than the one here, which its renewal ended
      "token" (when-not (or (= "pasted" (:kind s))
                            (< (or (:expiresAt m) js/Infinity) (or (:expiresAt s) 0)))
                (change! (shared-by m)))
      "signed-out" (when (shared? s) (change! out))
      nil)))

(defn start!
  "Joins the sign-in the tabs share, if there is one. f is told the user, or nil, whenever who
  is signed in changes other than in answer to Elm."
  [f]
  (reset! on-change f)
  (when oauth/client-id
    (oauth/listen! heard)
    (when (and (= "out" (:kind @session)) (oauth/flagged?))
      ;; no one asked for this, so its failure is not shown
      (.catch (renew! @session) (fn [_] nil)))))

;; ---- Signing in and out, as Elm asks

(defn ^:async paste!
  "Signs in with a personal access token, if GitHub accepts it. The user."
  [token]
  (let [s {:kind "pasted" :token (.trim token)}
        who (js-await (api/call s "GET" "/user" nil nil))]
    (answer! (assoc s :login (:login who) :name (or (:name who) "")))))

(defn ^:async sign-in!
  "Signs in with GitHub, for every tab. The user."
  []
  (let [s (js-await (issued (js-await (oauth/sign-in!)) out))
        user (answer! s)]
    (oauth/set-flag! true)
    (share! s)
    user))

(defn ^:async sign-out!
  "Forgets the token here, and a shared sign-in in every tab and in the cookie"
  []
  (let [before @session]
    (answer! out)
    (when (shared? before)
      (end-shared!)
      (js-await (oauth/alone #(oauth/post "/auth/signout" #js {}))))))

;; ---- Calls

(defn ^:async request
  "One API call as whoever is signed in (see api/call). A shared sign-in is renewed when its
  token is about to expire, or when GitHub refuses it, as another tab's renewal may have ended
  it; then the call is made once more."
  ([method path] (request method path nil nil))
  ([method path body] (request method path body nil))
  ([method path body accept]
   (when (expiring? @session) (js-await (renew! @session)))
   (let [used @session]
     (try (js-await (api/call used method path body accept))
          (catch :default e
            (when-not (and (= 401 (.-status e)) (shared? used)) (throw e))
            (js-await (renew! used)) ; does nothing when there is a newer token already
            (js-await (api/call @session method path body accept)))))))
