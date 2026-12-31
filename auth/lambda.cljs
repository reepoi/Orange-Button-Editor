(ns lambda
  "What AWS Lambda runs: exchange.cljs with the real GitHub and the secret from SSM Parameter Store"
  (:require ["@aws-sdk/client-ssm" :refer [SSMClient GetParameterCommand]] ; part of Lambda's Node runtime
            [exchange :as exchange]))

(def ^:private env (.-env js/process))

(def ^:private ssm (SSMClient. #js {}))

(def ^:private kept (atom nil))

(defn- ^:async secret
  "Read once, when first needed, and kept in memory"
  []
  (or @kept
      (let [got (js-await (.send ssm (GetParameterCommand. #js {:Name (.-SECRET_PARAMETER env) :WithDecryption true})))]
        (reset! kept (.. got -Parameter -Value)))))

(defn handler [event]
  (exchange/handle {:fetch js/fetch :client-id (.-GITHUB_CLIENT_ID env) :secret secret :log js/console.error} event))
