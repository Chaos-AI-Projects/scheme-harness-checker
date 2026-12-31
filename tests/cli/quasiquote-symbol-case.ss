;; HC-146: f never stops on the symbol quote. The case clause is a call of f for the datum quote.
(define (f x) `(1 quasiquote ,(case x (quote (f x)) (else 2)) 3))
