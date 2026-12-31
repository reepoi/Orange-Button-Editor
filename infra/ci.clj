;; The steps of .github/workflows/dev.yaml that take more than one command, run from the
;; repository's root after `terraform init` in infra/dev:
;;   bb infra/ci.clj plan          shows the Terraform plan in the run's summary
;;   bb infra/ci.clj upload dist   uploads the built site
;;   bb infra/ci.clj check dist    waits until CloudFront serves that build
(ns ci
  (:require [babashka.cli :as cli]
            [babashka.fs :as fs]
            [babashka.http-client :as http]
            [babashka.process :as p]
            [clojure.string :as str]))

(def terraform ["terraform" "-chdir=infra/dev"])

(defn- fail [& message]
  (binding [*out* *err*] (println (apply str message)))
  (System/exit 1))

(defn- output [name]
  (str/trim (:out (apply p/shell {:out :string} (conj terraform "output" "-raw" name)))))

(defn- summary! [text]
  (println text)
  (when-let [file (System/getenv "GITHUB_STEP_SUMMARY")]
    (spit file (str text "\n") :append true)))

(defn- step-output! [name value]
  (when-let [file (System/getenv "GITHUB_OUTPUT")]
    (spit file (str name "=" value "\n") :append true)))

(def content-types
  {"html" "text/html; charset=utf-8"
   "js" "text/javascript; charset=utf-8"
   "css" "text/css; charset=utf-8"
   "wasm" "application/wasm" ; WebAssembly.instantiateStreaming needs exactly this
   "yaml" "text/plain; charset=utf-8" ; CloudFront compresses no YAML type
   "ico" "image/x-icon"})

(defn- cache-control
  "How long a file may be kept; nil for one that pages.js would serve index.html in place of"
  [file]
  (cond
    (str/starts-with? file "assets/") "public, max-age=31536000, immutable"
    (= "ob.ico" file) "public, max-age=86400"
    (= "index.html" file) "no-cache"))

(defn plan
  "Without a lock: locking writes to the state bucket, which the plan role cannot do"
  []
  (let [{:keys [exit out]} (apply p/shell {:out :string :continue true}
                                  (conj terraform "plan" "-input=false" "-lock=false" "-no-color"))]
    (summary! (str "```\n" out "```"))
    (when-not (zero? exit) (System/exit exit))))

(defn upload
  "/assets/ goes first and index.html last, so no visitor gets an index.html whose assets are not
  there yet. Older assets stay, for tabs opened before this upload."
  [dist]
  (let [files (->> (fs/glob dist "**" {:hidden true})
                   (filter fs/regular-file?)
                   (map #(fs/unixify (fs/relativize dist %)))
                   (sort-by (juxt #(= "index.html" %) #(not (str/starts-with? % "assets/")) identity)))]
    ;; everything is checked before anything is sent
    (when-not (= "index.html" (last files)) (fail dist " has no index.html"))
    (doseq [file files]
      (when-not (cache-control file) (fail "pages.js would serve index.html in place of /" file))
      (when-not (content-types (fs/extension file)) (fail "No content type for " file)))
    (let [bucket (output "bucket")]
      (doseq [file files]
        (println "Uploading" file)
        (p/shell "aws" "s3" "cp" (str (fs/path dist file)) (str "s3://" bucket "/" file)
                 "--content-type" (content-types (fs/extension file))
                 "--cache-control" (cache-control file) "--only-show-errors")))))

(defn check
  "At CloudFront's own address, which works before the hostname's CNAME is made"
  [dist]
  (let [domain (output "distribution_domain")
        url (str "https://" domain "/gh/a/b/tree/v2.0")
        built (slurp (str (fs/path dist "index.html")))]
    (summary! (str "CloudFront's address: https://" domain))
    (step-output! "url" (output "url"))
    (loop [tries 12]
      (let [{:keys [status body error]} (try (http/get url {:throw false :timeout 10000})
                                             (catch Exception e {:error (or (ex-message e) (str (class e)))}))]
        (cond
          (= [200 built] [status body]) (println "CloudFront serves this build")
          (= 1 tries) (fail url " does not serve this build: " (or error (str "status " status)))
          :else (do (println "Not yet:" (or error (str "status " status)))
                    (Thread/sleep 10000)
                    (recur (dec tries))))))))

(def usage "Usage: bb infra/ci.clj plan | upload <dist> | check <dist>")

(defn- on-dist [f] (fn [{:keys [opts]}] (f (:dist opts))))

(def commands
  (let [dist {:args->opts [:dist] :require [:dist] :coerce {:dist :string} :restrict true}]
    [{:cmds ["plan"] :restrict true :fn (fn [_] (plan))}
     (assoc dist :cmds ["upload"] :fn (on-dist upload))
     (assoc dist :cmds ["check"] :fn (on-dist check))
     {:cmds [] :fn (fn [_] (fail usage))}]))

(when (= *file* (System/getProperty "babashka.file"))
  (cli/dispatch commands *command-line-args*
                {:error-fn (fn [{:keys [msg]}] (fail msg "\n" usage))}))
