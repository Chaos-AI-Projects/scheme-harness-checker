;; test-utils.ss
;; Shared test utilities for scheme-agent test suite.

(library (tests test-utils)
  (export assert-true
          assert-equal
          assert-raises
          string-contains
          test-summary
          test-exit
          get-pass-count
          get-fail-count)
  (import (chezscheme))

  ;; -------------------------------------------------------------------------
  ;; Counters (mutable, accessed via procedures)
  ;; -------------------------------------------------------------------------

  (define pass-count 0)
  (define fail-count 0)

  (define (get-pass-count) pass-count)
  (define (get-fail-count) fail-count)

  ;; -------------------------------------------------------------------------
  ;; Assertions
  ;; -------------------------------------------------------------------------

  (define (assert-true desc val)
    (if val
        (begin
          (set! pass-count (+ pass-count 1))
          (display "  PASS: ")
          (display desc)
          (newline))
        (begin
          (set! fail-count (+ fail-count 1))
          (display "  FAIL: ")
          (display desc)
          (newline))))

  (define (assert-equal desc actual expected)
    (assert-true (string-append desc " (expected "
                                (call-with-string-output-port
                                 (lambda (p) (display expected p)))
                                ", got "
                                (call-with-string-output-port
                                 (lambda (p) (display actual p)))
                                ")")
                 (equal? actual expected)))

  ;; Assert that thunk raises an exception.
  ;; Returns the exception condition for further inspection.
  (define (assert-raises desc thunk)
    (guard (exn
            (#t (set! pass-count (+ pass-count 1))
                (display "  PASS: ")
                (display desc)
                (newline)
                exn))
      (thunk)
      (set! fail-count (+ fail-count 1))
      (display "  FAIL: ")
      (display desc)
      (display " (no exception raised)")
      (newline)
      #f))

  ;; -------------------------------------------------------------------------
  ;; Helpers
  ;; -------------------------------------------------------------------------

  (define (string-contains haystack needle)
    (let ((hlen (string-length haystack))
          (nlen (string-length needle)))
      (let loop ((i 0))
        (cond
          ((> (+ i nlen) hlen) #f)
          ((string=? (substring haystack i (+ i nlen)) needle) #t)
          (else (loop (+ i 1)))))))

  ;; -------------------------------------------------------------------------
  ;; Summary
  ;; -------------------------------------------------------------------------

  (define (test-summary)
    (newline)
    (display "=== Results: ")
    (display pass-count)
    (display " passed, ")
    (display fail-count)
    (display " failed ===\n"))

  (define (test-exit)
    (test-summary)
    (when (> fail-count 0)
      (exit 1)))

  )
