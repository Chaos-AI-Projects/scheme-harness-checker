;; HC-85: let*-values bound as a parameter, then called.
(define (g let*-values x) (let*-values x 1))
