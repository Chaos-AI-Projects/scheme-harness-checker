;; HC-123: string-contains becomes h, so f and h call each other without end.
(define (f n) (string-contains n n))
(define (h n m) (f n))
(set! string-contains h)
(f "a")
