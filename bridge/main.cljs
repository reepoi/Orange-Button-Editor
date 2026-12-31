(ns main
  "Starts the Elm app and connects its ports to the bridge. In the sign-in popup, back from
  GitHub, there is no app, only the code to hand over."
  (:require ["../src/Main.elm" :refer [Elm]]
            [bridge :as bridge]
            [github :as github]
            [oauth :as oauth]
            [session :as session]
            [workspace :as workspace]))

(js/window.addEventListener "beforeunload"
                            (fn [e] (when (workspace/unsaved?) (.preventDefault e))))

(defn- start! []
  (let [app (.init (.-Main Elm) #js {:flags #js {:taxonomyRepo github/taxonomy-repo
                                                 :gitHub (session/user)
                                                 :gitHubSignIn (some? oauth/client-id)}})
        answer (fn [res] (.send (.. app -ports -fromBridge) res))]
    (.subscribe (.. app -ports -toBridge) (fn [req] (.then (bridge/handle req) answer)))
    ;; Elm's requests are numbered from 1; this answers none of them
    (session/start! (fn [user] (answer #js {:id 0 :tag "User" :user user})))))

(if (= oauth/callback-path js/location.pathname)
  (oauth/finish-popup!)
  (start!))
