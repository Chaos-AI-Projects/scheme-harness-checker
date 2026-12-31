;; HC-134: f never stops, and the call is in a plain list template.
(define (f n) (if (= n 0) '() `(,(f n) 1)))
