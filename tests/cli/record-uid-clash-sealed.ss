(define-record-type a (nongenerative u2) (fields x))
(define-record-type b (nongenerative u2) (sealed #t) (fields x))
