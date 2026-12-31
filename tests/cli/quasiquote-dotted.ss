;; HC-134: dotted pairs in a quasiquote template.
(define (ops x) `((+ . 1) (- . 1) ,(+ x 1)))
