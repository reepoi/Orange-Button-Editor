(ns exchange
  "The GitHub sign-in's server side (design doc, Deployment, Token exchange in Lambda): trades a
  sign-in code, or the refresh token in the cookie, for an access token. It holds the OAuth app's
  secret and stores nothing. No code, token or cookie is ever logged: only GitHub's error codes
  and the names of errors are.")

(def ^:private cookie-name "ob-editor-refresh")

(defn- cookie
  "Only this function gets it back, never a page's script. It has no end date, so it goes when
  the browser closes."
  [value]
  (str cookie-name "=" value "; HttpOnly; Secure; SameSite=Strict; Path=/auth"))

(def ^:private no-cookie (str (cookie "") "; Max-Age=0"))

(defn- answer
  ([status body] (answer status body nil))
  ([status body set-cookie]
   #js {:statusCode status
        :headers #js {"Content-Type" "application/json" "Cache-Control" "no-store"}
        :cookies (if set-cookie #js [set-cookie] #js [])
        :body (js/JSON.stringify body)}))

(defn- refused
  "error is a code the editor tells cases apart by; message is for the person"
  ([status error message] (refused status error message nil))
  ([status error message set-cookie]
   (answer status #js {:error error :message message} set-cookie)))

(defn- refresh-token [event]
  (let [start (str cookie-name "=")]
    (some-> (.find (or (.-cookies event) #js []) #(.startsWith % start))
            (.slice (.-length start))
            not-empty
            js/decodeURIComponent)))

(defn- body-of
  "The request's JSON object; nil when it is not one"
  [event]
  (try (let [text (or (.-body event) "")
             text (if (.-isBase64Encoded event) (.toString (js/Buffer.from text "base64") "utf8") text)
             body (js/JSON.parse text)]
         (when (= "object" (js/typeof body)) body))
       (catch :default _ nil)))

(defn- text? [x] (and (string? x) (< 0 (.-length x) 1000)))

(defn- ^:async ask-github
  "GitHub's answer to one token request, a success or an error it names. Throws when it gives
  neither."
  [{:keys [fetch client-id secret]} params]
  (let [res (js-await (fetch "https://github.com/login/oauth/access_token"
                             #js {:method "POST"
                                  :headers #js {"Accept" "application/json" "Content-Type" "application/json"}
                                  :body (js/JSON.stringify (js/Object.assign #js {:client_id client-id :client_secret (js-await (secret))} params))
                                  :signal (js/AbortSignal.timeout 8000)}))
        got (js-await (.json res))]
    (if (or (.-access_token got) (.-error got))
      got
      (throw (js/Error. (str "GitHub answered " (.-status res)))))))

(defn- signed-in
  "The access token goes to the page, the refresh token only into the cookie"
  [got]
  (answer 200
          #js {:token (.-access_token got) :expiresIn (or (.-expires_in got) nil)}
          (when (.-refresh_token got) (cookie (js/encodeURIComponent (.-refresh_token got))))))

(defn- ^:async token
  "A sign-in code, with the PKCE verifier that shows it was this browser that asked for it"
  [deps event]
  (let [body (body-of event)
        code (some-> body .-code)
        verifier (some-> body .-verifier)]
    (if-not (and (text? code) (text? verifier))
      (refused 400 "bad_request" "The sign-in request is incomplete.")
      (let [got (js-await (ask-github deps #js {:code code :code_verifier verifier}))]
        (if (.-access_token got)
          (signed-in got)
          (do ((:log deps) (str "token: " (.-error got)))
              (if (= "bad_verification_code" (.-error got))
                (refused 400 "expired" "GitHub no longer accepts this sign-in. Sign in again.")
                (refused 502 "github" "GitHub refused the sign-in."))))))))

(defn- ^:async refresh [deps event]
  (let [old (refresh-token event)]
    (if-not old
      (refused 401 "signed_out" "Sign in to GitHub.")
      (let [got (js-await (ask-github deps #js {:grant_type "refresh_token" :refresh_token old}))]
        (cond
          (.-access_token got) (signed-in got)
          ;; only this one means the sign-in is over; after any other the cookie may still work
          (= "bad_refresh_token" (.-error got))
          (refused 401 "signed_out" "The GitHub sign-in has ended. Sign in again." no-cookie)
          :else
          (do ((:log deps) (str "refresh: " (.-error got)))
              (refused 502 "github" "GitHub did not renew the sign-in.")))))))

(def ^:private routes
  {"/auth/token" token
   "/auth/refresh" refresh
   "/auth/signout" (fn [_ _] (answer 200 #js {} no-cookie))})

(defn ^:async handle
  "One request, as a Lambda function URL sends it. deps: :fetch, :client-id, :secret (a function
  that gives the app's secret) and :log. The browser itself says where a request comes from in
  Sec-Fetch-Site, which no script can set: SameSite alone lets other oballiance.org sites send
  the cookie."
  [deps event]
  (let [path (.-rawPath event)
        route (get routes path)]
    (cond
      (nil? route) (refused 404 "not_found" "There is nothing here.")
      (not= "POST" (.. event -requestContext -http -method)) (refused 405 "method" "Only POST is accepted.")
      (not= "same-origin" (aget (.-headers event) "sec-fetch-site")) (refused 403 "origin" "Only the editor can sign in here.")
      :else (try (js-await (route deps event))
                 (catch :default e
                   ((:log deps) (str path ": " (.-name e)))
                   (refused 502 "unavailable" "Sign-in is not working right now. Try again in a minute."))))))
