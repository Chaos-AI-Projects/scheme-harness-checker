;; test-safety.ss
;; Tests for (scheme-agent safety) and (scheme-agent tools scheme-eval).
;;
;; Usage:
;;   cd <harness-checker root>
;;   scheme --libdirs scheme-agent/src:src:<packrat-ext-path>:<packrat-examples-path> \
;;     --program scheme-agent/src/tests/test-safety.ss

(import (chezscheme)
        (scheme-agent safety)
        (scheme-agent tools scheme-eval)
        (scheme-agent tool-registry)
        (scheme-agent llm-client)
        (chaos json))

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

(define (string-contains haystack needle)
  (let ((hlen (string-length haystack))
        (nlen (string-length needle)))
    (let loop ((i 0))
      (cond
        ((> (+ i nlen) hlen) #f)
        ((string=? (substring haystack i (+ i nlen)) needle) #t)
        (else (loop (+ i 1)))))))

;; =========================================================================
;; Safety module tests
;; =========================================================================

(define (run-safety-tests)
  (display "=== safety.ss tests ===\n\n")

  ;; Test 1: safe arithmetic code passes validation
  (display "Test 1: safe arithmetic passes\n")
  (let ((result (validate-scheme-code "(+ 1 2)")))
    (assert-equal "returns ok" (car result) 'ok))

  ;; Test 2: safe multi-expression code passes
  (display "\nTest 2: safe multi-expression passes\n")
  (let ((result (validate-scheme-code
                 "(define (square x) (* x x)) (square 5)")))
    (assert-equal "returns ok" (car result) 'ok))

  ;; Test 3: unsafe system call is rejected
  (display "\nTest 3: system call rejected\n")
  (let ((result (validate-scheme-code "(system \"rm -rf /\")")))
    (assert-equal "returns violations" (car result) 'violations)
    (assert-true "mentions violation"
                 (> (string-length (cdr result)) 0)))

  ;; Test 4: non-terminating code is rejected
  (display "\nTest 4: non-terminating code rejected\n")
  (let ((result (validate-scheme-code "(define (f) (f)) (f)")))
    (assert-equal "returns violations" (car result) 'violations)
    (assert-true "mentions termination"
                 (string-contains (cdr result) "TERMINATION")))

  ;; Test 5: open-process-ports rejected (dangerous subprocess)
  (display "\nTest 5: open-process-ports rejected\n")
  (let ((result (validate-scheme-code
                 "(open-process-ports \"ls\" (buffer-mode block) (make-transcoder (utf-8-codec)))")))
    (assert-equal "returns violations" (car result) 'violations))

  ;; Test 6: eval/environment rejected
  (display "\nTest 6: eval rejected\n")
  (let ((result (validate-scheme-code "(eval '(system \"whoami\") (interaction-environment))")))
    (assert-equal "returns violations" (car result) 'violations))

  ;; Test 7: define-syntax rejected
  (display "\nTest 7: define-syntax rejected\n")
  (let ((result (validate-scheme-code
                 "(define-syntax bad (syntax-rules () ((_ x) x))) (bad (+ 1 2))")))
    (assert-equal "returns violations" (car result) 'violations))

  ;; Test 8: empty code (harness-checker may reject or accept)
  (display "\nTest 8: empty code handled gracefully\n")
  (let ((result (validate-scheme-code "")))
    (assert-true "returns ok or violations"
                 (or (eq? (car result) 'ok)
                     (eq? (car result) 'violations))))

  ;; Test 9: syntax error in code
  (display "\nTest 9: syntax error handled\n")
  (let ((result (validate-scheme-code "(define (f x) (* x")))
    (assert-equal "returns violations" (car result) 'violations))

  ;; Test 10: file I/O rejected
  (display "\nTest 10: file I/O rejected\n")
  (let ((result (validate-scheme-code "(open-input-file \"/etc/passwd\")")))
    (assert-equal "returns violations" (car result) 'violations))
  )

;; =========================================================================
;; Scheme eval tool tests
;; =========================================================================

(define (run-eval-tool-tests)
  (display "\n=== scheme-eval tool tests ===\n\n")

  (let ((tool (scheme-eval-tool)))

    ;; Test 11: tool has correct name
    (display "Test 11: tool name\n")
    (assert-equal "tool name" (tool-name tool) "execute_scheme_code")

    ;; Test 12: safe code returns result
    (display "\nTest 12: safe code eval returns result\n")
    (let* ((input (vector (cons "code" "(+ 1 2)")))
           (result ((tool-handler tool) input))
           (parsed (call-with-port (open-string-input-port result) json-read)))
      (assert-true "result is string" (string? result))
      (assert-equal "result value" (json-ref parsed "result") "3"))

    ;; Test 13: unsafe code returns error
    (display "\nTest 13: unsafe code returns error\n")
    (let* ((input (vector (cons "code" "(system \"echo hi\")")))
           (result ((tool-handler tool) input))
           (parsed (call-with-port (open-string-input-port result) json-read)))
      (assert-true "has error field" (string? (json-ref parsed "error" #f)))
      (assert-true "mentions violation"
                   (string-contains (json-ref parsed "error") "VIOLATION")))

    ;; Test 14: multi-expression code returns last result
    (display "\nTest 14: multi-expression returns last result\n")
    (let* ((input (vector (cons "code"
                                "(define (square x) (* x x)) (square 7)")))
           (result ((tool-handler tool) input))
           (parsed (call-with-port (open-string-input-port result) json-read)))
      (assert-equal "result value" (json-ref parsed "result") "49"))

    ;; Test 15: code with display captures output
    (display "\nTest 15: display output captured\n")
    (let* ((input (vector (cons "code"
                                "(display \"hello\") (newline) 42")))
           (result ((tool-handler tool) input))
           (parsed (call-with-port (open-string-input-port result) json-read)))
      (assert-true "has output field"
                   (string-contains (json-ref parsed "output" "") "hello"))
      (assert-equal "result value" (json-ref parsed "result") "42"))

    ;; Test 16: code that raises runtime exception returns error
    ;; Use division by zero which passes whitelist but fails at runtime
    (display "\nTest 16: runtime exception returns error\n")
    (let* ((input (vector (cons "code" "(/ 1 0)")))
           (result ((tool-handler tool) input))
           (parsed (call-with-port (open-string-input-port result) json-read)))
      (assert-true "has error field" (string? (json-ref parsed "error" #f)))
      (assert-true "error message is non-empty"
                   (> (string-length (json-ref parsed "error")) 0)))

    ;; Test 17: call/cc not available (not whitelisted)
    (display "\nTest 17: call/cc rejected\n")
    (let* ((input (vector (cons "code" "(call/cc (lambda (k) (k 42)))")))
           (result ((tool-handler tool) input))
           (parsed (call-with-port (open-string-input-port result) json-read)))
      (assert-true "has error field" (string? (json-ref parsed "error" #f))))

    ;; Test 18: using whitelisted format works
    (display "\nTest 18: whitelisted format works\n")
    (let* ((input (vector (cons "code" "(format \"~a + ~a = ~a\" 1 2 3)")))
           (result ((tool-handler tool) input))
           (parsed (call-with-port (open-string-input-port result) json-read)))
      (assert-equal "result value" (json-ref parsed "result") "1 + 2 = 3"))

    ;; Test 19: whitelisted list operations work
    (display "\nTest 19: list operations work\n")
    (let* ((input (vector (cons "code"
                                "(filter odd? (list 1 2 3 4 5))")))
           (result ((tool-handler tool) input))
           (parsed (call-with-port (open-string-input-port result) json-read)))
      (assert-true "result contains filtered list"
                   (string-contains (json-ref parsed "result") "1")))
    ))

;; =========================================================================
;; Run all tests
;; =========================================================================

(run-safety-tests)
(run-eval-tool-tests)

(newline)
(display "=== Results: ")
(display pass-count)
(display " passed, ")
(display fail-count)
(display " failed ===\n")
(when (> fail-count 0)
  (exit 1))
