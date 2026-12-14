;; HC-85: a quasiquote template with a dotted tail.
(define (f x) `(1 ,@x . 2))
