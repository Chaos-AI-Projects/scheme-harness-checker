;; HC-123: cdr returns its argument here, so f calls itself without end.
(define (f l) (case 1 (else (define (cdr x) x) (if (null? l) 0 (f (cdr l))))))
(f '(1 2))
