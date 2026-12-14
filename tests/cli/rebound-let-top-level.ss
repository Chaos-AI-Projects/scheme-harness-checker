;; HC-79: let defined at top level, then called in named-let shape.
(define let 1)
(let begin-unsafe (let ((e 1)) e))
