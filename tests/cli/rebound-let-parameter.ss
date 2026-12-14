;; HC-79: let bound as a parameter, then called in named-let shape.
(define (f let) (let begin-unsafe (let ((e 1)) e)))
