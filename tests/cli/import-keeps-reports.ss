;; import is Chez syntax the whitelist rejects, but the later passes handle
;; it, so its type error and termination violation must still be reported.
(import (rnrs))
(define (f x) (string-length x))
(f 42)
(define (spin n) (spin n))
