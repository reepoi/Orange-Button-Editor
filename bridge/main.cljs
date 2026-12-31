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
        {:keys [toBridge fromBridge userChanged]} (.-ports app)]
    (.subscribe toBridge (fn [req] (.then (bridge/handle req) #(.send fromBridge %))))
    (session/start! #(.send userChanged %))))

(if (= oauth/callback-path js/location.pathname)
  (oauth/finish-popup!)
  (start!))
