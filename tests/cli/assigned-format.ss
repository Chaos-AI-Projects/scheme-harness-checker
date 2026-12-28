;; HC-123: format becomes f, so f calls itself without end.
(define (f n) (format "x"))
(set! format f)
(f "1")
