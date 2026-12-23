;; test-embedding.ss
;; Tests for (scheme-agent embedding) — hits Ollama at http://127.0.0.1:11434.
;;
;; Usage:
;;   scheme --libdirs ../src:<packrat-ext-path>:<packrat-examples-path> --program test-embedding.ss
;;
;; Requires a running Ollama instance with the nomic-embed-text model pulled.

(import (rnrs)
        (scheme-agent embedding))

(define pass-count 0)
(define fail-count 0)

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

;; All elements of a list are numbers.
(define (all-numbers? lst)
  (for-all number? lst))

(define (run-tests)
  (define client (make-embedding-client "nomic-embed-text:latest"
                                        "http://127.0.0.1:11434"))
  (display "=== scheme-agent embedding client tests ===\n\n")

  ;; Test 1: client record accessors
  (display "Test 1: client record accessors\n")
  (assert-equal "model accessor" (embedding-client-model client)
                "nomic-embed-text:latest")
  (assert-equal "endpoint accessor" (embedding-client-endpoint client)
                "http://127.0.0.1:11434")

  ;; Test 2: embed returns a 768-dimensional vector of numbers
  (display "\nTest 2: embed returns a 768-float vector\n")
  (guard (exn
          (#t (set! fail-count (+ fail-count 1))
              (display "  FAIL: exception raised: ")
              (display (condition-message exn))
              (newline)))
    (let ((vec (embed client "The quick brown fox jumps over the lazy dog.")))
      (assert-true "result is a list" (list? vec))
      (assert-equal "result has 768 dimensions" (length vec) 768)
      (assert-true "all elements are numbers" (all-numbers? vec))
      (assert-true "not all elements are zero"
                   (exists (lambda (x) (not (zero? x))) vec))))

  ;; Test 3: embedding is deterministic for identical input
  (display "\nTest 3: identical input -> identical embedding\n")
  (guard (exn
          (#t (set! fail-count (+ fail-count 1))
              (display "  FAIL: exception raised: ")
              (display (condition-message exn))
              (newline)))
    (let ((a (embed client "consistency check"))
          (b (embed client "consistency check")))
      (assert-true "two embeds of same text are equal" (equal? a b))))

  ;; Test 4: different inputs -> different embeddings (content sensitivity)
  (display "\nTest 4: different input -> different embedding\n")
  (guard (exn
          (#t (set! fail-count (+ fail-count 1))
              (display "  FAIL: exception raised: ")
              (display (condition-message exn))
              (newline)))
    (let ((cat (embed client "I love cats."))
          (finance (embed client "Quarterly tax accounting report.")))
      (assert-true "embeddings of unrelated texts differ"
                   (not (equal? cat finance)))))

  ;; Summary
  (newline)
  (display "=== Results: ")
  (display pass-count)
  (display " passed, ")
  (display fail-count)
  (display " failed ===\n")
  (when (> fail-count 0)
    (exit 1)))

(run-tests)
