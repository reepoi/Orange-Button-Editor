(ns deliver
  "Handing a text to the person. It is done here, not in Elm, since an example can be a few
  megabytes.")

(defn download! [text filename type]
  (let [url (js/URL.createObjectURL (js/Blob. #js [text] #js {:type type}))
        a (js/document.createElement "a")]
    (set! (.-href a) url)
    (set! (.-download a) filename)
    (.click a)
    (js/setTimeout #(js/URL.revokeObjectURL url) 1000)))

(defn copy! [text] (.writeText js/navigator.clipboard text))

(defn ^:async deliver!
  "Copies the text or downloads it, as how says"
  [how text filename type]
  (if (= "copy" how)
    (js-await (copy! text))
    (download! text filename type)))
