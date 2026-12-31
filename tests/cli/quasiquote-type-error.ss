;; HC-134: type errors in unquoted code, and data that only looks like one.
(define (f x) `((string-length 7) ,(string-length 5) . ,(string-append 6 "a")))
