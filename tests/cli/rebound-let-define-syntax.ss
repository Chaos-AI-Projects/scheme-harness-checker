;; HC-79: let bound inside a define-syntax argument, which the walker does not enter.
(define-syntax foo (lambda (let) (let begin-unsafe (let ((e 1)) e))))
