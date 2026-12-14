;; HC-85: let*-values defined in a library body, then called with a non-list operand.
(library (m) (export) (import (rnrs))
  (define let*-values 1)
  (define (g x) (let*-values x 1)))
