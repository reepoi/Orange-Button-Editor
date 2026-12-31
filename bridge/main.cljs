(ns main
  "Starts the Elm app and connects its ports to the bridge."
  (:require ["../src/Main.elm" :refer [Elm]]
            [bridge :as bridge]
            [github :as github]
            [workspace :as workspace]))

(js/window.addEventListener "beforeunload"
                            (fn [e] (when (workspace/unsaved?) (.preventDefault e))))

(let [app (.init (.-Main Elm) #js {:flags #js {:taxonomyRepo github/taxonomy-repo
                                                        :gitHub (github/user)}})]
  (.subscribe (.. app -ports -toBridge)
              (fn [req]
                (.then (bridge/handle req)
                       (fn [res] (.send (.. app -ports -fromBridge) res))))))
