;; HC-86: pass 2 walked a dotted case-lambda clause as a call.
(define f (case-lambda ((a . b) a)))
