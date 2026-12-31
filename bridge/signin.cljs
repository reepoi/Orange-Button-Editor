(ns signin
  "What happens to the sign-in in one tab, decided without doing anything: step takes a state and
  an event and gives the next state and the effects, which session.cljs carries out. Every change
  goes through here, so what arrives late meets the state as it is then.

  A state's :is is one of
  \"out\"      no one is signed in: signed out, or never signed in
  \"joining\"  the browser has a sign-in and this tab does not have it yet
  \"in\"       signed in, with :session {:token :login :name :expiresAt :signIn}, expiresAt in ms
             or nil, and signIn the ID of the sign-in it is of, which renewals keep

  out and joining differ in what they take: a renewed token signs in a tab that is joining, and
  never one that is out, as the renewal may have begun before the signing out.")

(defn expiring?
  "Whether the session's token ends within five minutes of now"
  [session now]
  (let [ends (:expiresAt session)]
    (and (some? ends) (< (- ends now) 300000))))

(defn works?
  "Whether there is a session whose token has not ended by now"
  [session now]
  (and (some? session) (or (nil? (:expiresAt session)) (< now (:expiresAt session)))))

(defn initial
  "The state of a tab that kept session, or nil, from before a reload. current is the ID of
  the browser's sign-in, or nil: if the session is of another, someone signed out, and maybe in
  as someone else, in another tab while this one could not hear it."
  [session current]
  (if (and current (:login session) (= current (:signIn session))) {:is "in" :session session} {:is "out"}))

(defn awaits?
  "Whether a renewal in place of the token stale, nil for a tab that is joining, is still of use"
  [state stale]
  (case (:is state)
    "in" (= stale (:token (:session state)))
    "joining" (nil? stale)
    "out" false))

(defn- to
  "The next state, with the effects, and Elm told when someone else is signed in now"
  [state next effects]
  {:state next
   :effects (if (= (or (:login (:session state)) nil) (or (:login (:session next)) nil))
              effects
              (conj effects {:do "tell-elm"}))})

(defn- stay [state] {:state state :effects []})

(defn- older?
  "Whether the session was given before the one here, whose renewal then ended it"
  [session here]
  (< (or (:expiresAt session) js/Infinity) (or (:expiresAt here) 0)))

(defn step
  "The events:
  start       the tab has loaded; :flagged tells whether the browser has a sign-in
  signed-in   the person signed in here, which gave :session. Elm learns of it from the answer.
  sign-out    the person signs out here. Elm knows.
  renewed     :session came in place of the token :stale
  ended       GitHub has ended the sign-in the token :stale was of
  heard-want  another tab asks for the session, at :now
  heard-token another tab has :session; :new when the person signed in there, not for a renewal
  heard-out   signed out in another tab
  The effects: renew, share (:session, :new) with the other tabs, end-others, tell-elm."
  [state event]
  (let [session (:session event)
        in {:is "in" :session session}
        out {:is "out"}]
    (case (:type event)
      "start" (if (and (= "out" (:is state)) (:flagged event))
                {:state {:is "joining"} :effects [{:do "renew"}]}
                (stay state))
      "signed-in" {:state in :effects [{:do "share" :session session :new true}]}
      "sign-out" {:state out :effects [{:do "end-others"}]}
      "renewed" (if (awaits? state (:stale event))
                  (to state in [{:do "share" :session session :new false}])
                  (stay state))
      "ended" (if (awaits? state (:stale event))
                (to state out [{:do "end-others"}])
                (stay state))
      "heard-want" (if (and (= "in" (:is state)) (not (expiring? (:session state) (:now event))))
                     {:state state :effects [{:do "share" :session (:session state) :new false}]}
                     (stay state))
      "heard-token" (if (case (:is state)
                          "in" (not (older? session (:session state)))
                          "joining" true
                          "out" (:new event))
                      (to state in [])
                      (stay state))
      "heard-out" (to state out []))))
