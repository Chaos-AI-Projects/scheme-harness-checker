;; HC-86: pass 1 walked a dotted let-values formals list as a call.
(define (f z) (let-values (((a . b) (values 1 2))) a))
