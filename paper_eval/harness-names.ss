;; harness-names.ss
;; Allowlisted procedures that plain Chez lacks, so the harness supplies them
;; (HC-117). Without this a program that uses one is accepted, then fails.

;; The index where needle first starts in haystack, or #f.
(define (string-contains haystack needle)
  (let ((last (- (string-length haystack) (string-length needle)))
        (n (string-length needle)))
    (let loop ((i 0))
      (cond ((> i last) #f)
            ((string=? (substring haystack i (+ i n)) needle) i)
            (else (loop (+ i 1)))))))
