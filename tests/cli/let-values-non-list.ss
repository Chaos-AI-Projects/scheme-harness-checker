;; HC-85: let*-values is not a core form, so Chez reads it as a call.
(define (g x) (let*-values x 1))
