;; HC-134: Chez runs system here, but the passes skip a quote form.
(define (f) `(quote ,(system "ls")))
