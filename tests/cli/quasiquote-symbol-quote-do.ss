;; HC-147: the loop never stops, since the set! in its body runs.
(define (f n) (do ((i 0 (+ i 1))) ((>= i 10) 1) `(1 quote ,(set! i 0) 3)))
