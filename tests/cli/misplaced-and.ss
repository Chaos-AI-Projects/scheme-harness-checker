;; HC-123: cdr returns its argument here, so f calls itself without end.
(and (define (cdr x) x))
(define (f l) (if (null? l) 0 (f (cdr l))))
(f '(1 2))
