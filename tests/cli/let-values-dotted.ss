;; HC-86: a dotted formals list raised in length in the type pass.
(define (f) (let-values (((a . b) (values 1 2))) a))
