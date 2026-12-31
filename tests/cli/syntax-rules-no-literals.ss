;; HC-134: a macro with no literals, the usual form.
(define-syntax my-or (syntax-rules () ((_ a b) (let ((t a)) (if t t b)))))
(define (f x) (my-or x 1))
