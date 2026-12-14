;; HC-79: let defined in a library body, then called in named-let shape.
(library (m) (export) (import (rnrs))
  (define let 1)
  (let begin-unsafe (let ((e 1)) e)))
