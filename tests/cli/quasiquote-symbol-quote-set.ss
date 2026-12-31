;; HC-147: f never stops. Chez reads quote here as a symbol in the list, so the set! runs.
(define (f l) (if (null? l) 0 (begin `(1 quote ,(set! l (cons 1 l)) 3) (f (cdr l)))))
