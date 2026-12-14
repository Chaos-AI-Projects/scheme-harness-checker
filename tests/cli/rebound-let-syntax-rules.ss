;; HC-79: letrec and let* bound inside a syntax-rules call.
(define (g) (syntax-rules (lambda (letrec) (letrec ((e 1)) e)) (lambda (let*) (let* (e 1) e))))
