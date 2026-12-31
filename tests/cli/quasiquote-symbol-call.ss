;; HC-146: f never stops. Chez reads quasiquote here as a symbol in the list.
(define (f x) `(1 quasiquote ,(let ((p (cons f 1))) ((car p) x)) 3))
