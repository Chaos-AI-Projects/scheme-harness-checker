(define (f n) (if (<= n 0) 0 (f (- n 1))))
(display (f 1e300))
