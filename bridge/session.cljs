(ns session
  "Who is signed in to GitHub, and the calls made as them. The session comes from signing in with
  GitHub (oauth.cljs). It is the same in every tab, is renewed before it expires, and is kept in
  the tab's sessionStorage, so a reload stays signed in. The token never reaches Elm. What
  each thing that happens does to the session is decided in signin.cljs, and carried out here."
  (:require [api :as api]
            [oauth :as oauth]
            [signin :as signin]))

;; ---- The session

(def ^:private stored "ob-editor.session")

(def ^:private state
  (atom (signin/initial (try (js/JSON.parse (js/sessionStorage.getItem stored))
                             (catch :default _ nil))
                        (oauth/current))))

(defn- session [] (or (:session @state) nil))

(defn user
  "{:login :name} of who is signed in, or nil: as Elm takes it, so null and never undefined"
  []
  (if-let [{:keys [login name]} (session)] {:login login :name name} nil))

(defn login [] (:login (session)))

(defn- keep! [s]
  (try (if s
         (js/sessionStorage.setItem stored (js/JSON.stringify s))
         (js/sessionStorage.removeItem stored))
       (catch :default _ nil)))

;; ---- What happens to it

(def ^:private on-change (atom (fn [_] nil)))

(declare renew!)

(defn- carry-out! [effect]
  (case (:do effect)
    "tell-elm" (@on-change (user))
    "share" (do (when (:new effect) (oauth/set-current! (:signIn (:session effect))))
                (oauth/tell! (assoc (:session effect) :type "token" :new (:new effect))))
    ;; for the tabs open now, and those opened later
    "end-others" (do (oauth/set-current! nil)
                     (oauth/tell! #js {:type "signed-out"}))
    ;; no one asked for this, so its failure is not shown
    "renew" (.catch (renew! nil) (fn [_] nil))))

(defn- happened!
  "The only code that changes the session"
  [event]
  (let [{next :state effects :effects} (signin/step @state event)]
    (reset! state next)
    (keep! (session))
    (doseq [e effects] (carry-out! e))))

(defn- shared-by
  "The session in another tab's message"
  [{:keys [token login name expiresAt signIn]}]
  {:token token :login login :name name :expiresAt expiresAt :signIn signIn})

(defn- heard
  "A message from another tab"
  [m]
  (case (:type m)
    "want" (happened! {:type "heard-want" :now (js/Date.now)})
    "token" (happened! {:type "heard-token" :session (shared-by m) :new (:new m)})
    "signed-out" (happened! {:type "heard-out"})
    nil))

(defn start!
  "Joins the sign-in the tabs share, if there is one. f is told the user, or nil, whenever who
  is signed in changes other than in answer to Elm."
  [f]
  (reset! on-change f)
  (when oauth/client-id
    (oauth/listen! heard)
    (happened! {:type "start" :flagged (some? (oauth/current))})))

;; ---- Renewing it

(defn- ^:async issued
  "The session for a token the function in auth/ has just given, in place of before's,
  of the sign-in with the ID sign-in"
  [{:keys [token expiresIn]} before sign-in]
  (let [s {:token token :signIn sign-in :expiresAt (when expiresIn (+ (js/Date.now) (* 1000 expiresIn)))}
        who (try (js-await (api/call token "GET" "/user" nil nil))
                 ;; a renewed token is kept whatever GitHub says of it, as the one before no longer works
                 (catch :default e (if (:login before) before (throw e))))]
    (assoc s :login (:login who) :name (or (:name who) ""))))

(defn- ^:async renewed
  "A newer session than stale: another tab's, else one with a new token"
  [stale]
  (if-let [sign-in (oauth/current)]
    (if-let [theirs (js-await (oauth/ask-tabs (:token stale)))]
      (shared-by theirs)
      (js-await (issued (js-await (oauth/post "/auth/refresh" #js {})) stale sign-in)))
    (throw (js/Object.assign (js/Error. "The GitHub sign-in has ended. Sign in again.") #js {:code "signed_out"}))))

(defn- renew!
  "Gets a newer session than stale, or the first one when that is nil, unless the tab has
  no more use for it once its turn comes"
  [stale]
  (oauth/alone
   ^:async (fn []
     (when (signin/awaits? @state (:token stale))
       (try (happened! {:type "renewed" :stale (:token stale) :session (js-await (renewed stale))})
            (catch :default e
              (when (= "signed_out" (.-code e))
                (happened! {:type "ended" :stale (:token stale)}))
              (throw e)))))))

;; ---- Signing in and out, as Elm asks

(defn ^:async sign-in!
  "Signs in with GitHub, for every tab. The user."
  []
  (let [code (js-await (oauth/ask-code!))]
    (js-await (oauth/changing-account
               ;; the cookie is of whichever answer comes last, so a renewal under way, which may
               ;; be of another account, ends first
               (fn []
                 (oauth/alone
                  ^:async (fn []
                    (let [got (js-await (oauth/post "/auth/token" code))]
                      (happened! {:type "signed-in" :session (js-await (issued got nil (oauth/random)))})))))))
    (user)))

(defn ^:async sign-out!
  "Forgets the token in every tab, and the cookie, once nothing is being sent to GitHub"
  []
  (js-await (oauth/changing-account
             (fn []
               (happened! {:type "sign-out"})
               (oauth/alone #(oauth/post "/auth/signout" #js {}))))))

(defn ^:async as-one
  "Runs f, which changes something on GitHub in several calls, all as the same account: no tab
  signs in or out before it is done"
  [f]
  (js-await (oauth/keeping-account
             (fn []
               (when-not (session) (throw (js/Error. "You are not signed in to GitHub. Sign in, then try again.")))
               ;; another tab may have changed it just before, and its message not be here yet
               (when-not (contains? #{(:signIn (session)) "unknown"} (oauth/current))
                 (throw (js/Error. "Another tab signed in or out of GitHub just now. Try again.")))
               (f)))))

;; ---- Calls

(defn ^:async request
  "One API call as whoever is signed in (see api/call). The sign-in is renewed when its
  token is about to expire, though one that cannot be renewed is used while it works, or when GitHub refuses it, as another tab's renewal may have ended
  it; then the call is made once more."
  ([method path] (request method path nil nil))
  ([method path body] (request method path body nil))
  ([method path body accept]
   (when (signin/expiring? (session) (js/Date.now))
     (try (js-await (renew! (session)))
          (catch :default e
            (when-not (signin/works? (session) (js/Date.now)) (throw e)))))
   (let [used (session)]
     (try (js-await (api/call (:token used) method path body accept))
          (catch :default e
            (when-not (and (= 401 (.-status e)) used) (throw e))
            (js-await (renew! used)) ; does nothing when there is a newer token already
            (js-await (api/call (:token (session)) method path body accept)))))))
