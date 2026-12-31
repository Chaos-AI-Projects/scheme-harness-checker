(define (f x) (case x (((let loop ((i 0)) (loop i)) (f x)) 1) (else 2)))
(f 1)
