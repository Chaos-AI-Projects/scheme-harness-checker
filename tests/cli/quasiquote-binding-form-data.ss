;; HC-134: data shaped like malformed binding forms.
(define (f x) `((let* (x) 1) (let x 1 2) (1 (lambda)) (if . 1) ,x))
