;; HC-134: x is a number and a string in one template.
(define (f x) `(,(+ x 1) ,(string-length x)))
