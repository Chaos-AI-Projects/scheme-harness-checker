;; HC-134: an empty list in a quasiquote template.
(define (f x) `(,x ()))
