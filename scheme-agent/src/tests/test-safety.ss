;; test-safety.ss
;; Tests for (scheme-agent safety) and (scheme-agent tools scheme-eval).
;;
;; Usage:
;;   cd <harness-checker root>
;;   scheme --libdirs scheme-agent/src:src:<packrat-ext-path>:<packrat-examples-path> \
;;     --program scheme-agent/src/tests/test-safety.ss

(import (chezscheme)
        (scheme-agent safety)
        (scheme-agent procedures)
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

;; What validate-scheme-code says of a program when the checker is only this:
;; it prints OK and does ending.
(define (verdict-of-checker ending)
  (let ((path (format "/tmp/test-safety-checker-~a.ss" (random 1000000000))))
    (call-with-output-file path
      (lambda (p)
        (format p "(import (chezscheme)) (display \"OK: No violations found.\\n\") (flush-output-port) ~s" ending)))
    (let ((result (validate-scheme-code "(+ 1 2)" (make-safety-config "" path "unused" #f #f))))
      (delete-file path)
      result)))

(define (run-checker-exit-tests)
  (display "\n=== how the checker ended ===\n\n")
  (assert-equal "accepted when it exits with 0" (verdict-of-checker '(exit 0)) '(ok))
  ;; A checker that says OK and then fails has not accepted anything.
  (assert-equal "refused when it exits with 1" (verdict-of-checker '(exit 1)) '(violations . "OK: No violations found.\n"))
  (assert-equal "refused when it is killed"
                (car (verdict-of-checker '(system (format "kill -9 ~a" (get-process-id))))) 'violations)
  ;; Chez's collector reaps children that ended, and then waitpid finds none
  ;; and writes no status. Reading the exit code from it refused about one
  ;; accepted program in a hundred. Here reading a long stderr makes the
  ;; collector run after the end, and the memory a status would be written to
  ;; is freed with something in it.
  (for-each foreign-free
            (map (lambda (i) (let ((b (foreign-alloc 4))) (foreign-set! 'int b 0 -1) b)) (iota 100)))
  (assert-equal "accepted when the collector reaps it first"
                (parameterize ((collect-trip-bytes 1000))
                  (verdict-of-checker '(begin (display (make-string 60000 #\x) (current-error-port)) (exit 0))))
                '(ok)))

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
;; Programs that call recalled procedures
;; =========================================================================

(define take-k "(define (take-k k xs) (if (= k 0) '() (cons (car xs) (take-k (- k 1) (cdr xs)))))")
(define apply-all "(define (apply-all f xs) (if (null? xs) '() (cons (f (car xs)) (apply-all f (cdr xs)))))")
;; Accepted with a call that gives it a whole number, and not alone.
(define count-up "(define (count-up n) (let loop ((i 0) (acc '())) (if (= i n) acc (loop (+ i 1) (cons i acc)))))")

(define (run-recalled-tests)
  (define tool (scheme-eval-tool))
  (define (run-with recalled code)
    (parameterize ((recalled-procedures recalled))
      (let ((result ((tool-handler tool) (vector (cons "code" code)))))
        (call-with-port (open-string-input-port result) json-read))))
  (define (run code)
    (run-with (list (cons "take-k" take-k) (cons "apply-all" apply-all) (cons "count-up" count-up)) code))
  ;; What a run returned under field, or #f.
  (define (field r name) (json-ref r name #f))
  (define (refused? r text) (and (field r "error") (string-contains (field r "error") text)))

  (display "\n=== recalled procedures ===\n\n")

  (display "Test 20: the seven programs of the plan\n")
  (assert-equal "a stored procedure passes alone" (validate-scheme-code take-k) '(ok))
  (let ((r (run "(display \"x\") (take-k 2 '(1 2 3))")))
    (assert-equal "a program that calls it runs with it" (field r "result") "(1 2)")
    (assert-equal "and prints as before" (field r "output") "x")
    (assert-equal "the result names what was loaded, and no more" (field r "loaded") '("take-k")))
  (let ((r (run-with '() "(take-k 2 '(1 2 3))")))
    (assert-true "without it the name is unknown" (refused? r "take-k (unbound)"))
    (assert-equal "and nothing was loaded" (field r "loaded") #f))
  (let ((r (run "(take-k 2 5)")))
    (assert-true "a number where a list belongs is a type error" (refused? r "TYPE ERRORS"))
    (assert-equal "the refusal names what was loaded" (field r "loaded") '("take-k"))
    (assert-equal "and shows the program as the model wrote it" (field r "code") "(take-k 2 5)"))
  (assert-equal "one that applies a procedure passes alone" (validate-scheme-code apply-all) '(ok))
  (assert-true "but not given a procedure that calls it without end"
               (refused? (run "(define (spin x) (apply-all spin (list x))) (spin 1)") "no-decreasing-arg"))
  (let ((r (run "(define (take-k k xs) 'mine) (take-k 2 '(1 2 3))")))
    (assert-equal "a name the program defines is its own" (field r "result") "mine")
    (assert-equal "so nothing is loaded" (field r "loaded") #f))

  (display "\nTest 21: which names are loaded\n")
  (let ((r (run "(take-k 1 (apply-all abs '(-1 2)))")))
    (assert-equal "every one the program calls" (field r "result") "(1)")
    (assert-equal "in the order recalled" (field r "loaded") '("take-k" "apply-all")))
  (let ((r (run "(let ((take-k 5)) (list take-k 'apply-all))")))
    (assert-equal "a local variable or a quoted name is none" (field r "result") "(5 apply-all)")
    (assert-equal "so nothing is loaded for it" (field r "loaded") #f))
  (let ((r (run-with (list (cons "take-k" take-k) (cons "reverse" "(define (reverse xs) 'stored)"))
                     "(take-k 1 (reverse '(1 2)))")))
    (assert-equal "a built-in keeps its meaning beside a stored one of its name" (field r "result") "(2)")
    (assert-equal "which is not loaded" (field r "loaded") '("take-k")))
  (let ((r (run-with (list (cons "make-table" "(define (make-table) '())")
                           (cons "table" "(define (table) 1)"))
                     "(make-table)")))
    (assert-equal "a name inside a longer one is not that name" (field r "loaded") '("make-table")))
  (assert-equal "a name only Chez knows can be a stored one"
                (field (run-with (list (cons "list-head" "(define (list-head xs n) 'stored)")) "(list-head '(1) 1)") "result")
                "stored")
  (assert-true "a name nobody knows is refused still" (refused? (run "(take-k 1 (nope))") "nope (unbound)"))
  (assert-true "a program that redefines a built-in a stored one uses is refused"
               (refused? (run "(define (car x) 1) (take-k 1 '(5))") "car (used-before-definition)"))

  (display "\nTest 21b: two that keep the same data\n")
  (let* ((stack "(define stack '())\n")
         (push (cons "push!" (string-append stack "(define (push! x) (set! stack (cons x stack)) x)")))
         (peek (cons "peek" (string-append stack "(define (peek) (if (null? stack) 'empty (car stack)))")))
         (r (run-with (list push peek) "(push! 1) (peek)")))
    (assert-true "are refused, for each would have its own"
                 (refused? r "VIOLATION: Code failed safety check.\npush! and peek"))
    (assert-equal "with both named" (field r "loaded") '("push!" "peek"))
    (assert-equal "the program shown" (field r "code") "(push! 1) (peek)")
    (assert-equal "and one of them alone runs" (field (run-with (list push peek) "(peek)") "result") "empty"))

  (let ((r (run-with (list (cons "leaf" "(define nil (list 'nil))\n(define (leaf) nil)")
                           (cons "leaf?" "(define nil (list 'nil))\n(define (leaf? t) (eq? t nil))"))
                     "(leaf? (leaf))")))
    (assert-equal "a constant nothing changes is one object to both" (field r "result") "#t"))

  (display "\nTest 22: the checker reads the whole, not the parts\n")
  (assert-equal "a stored loop refused alone" (car (validate-scheme-code count-up)) 'violations)
  (assert-equal "runs with a call it can judge" (field (run "(count-up 3)") "result") "(2 1 0)")
  (let ((r (run "(count-up 2.5)")))
    (assert-true "and is refused where it cannot" (refused? r "no-decreasing-arg"))
    (assert-equal "with its name on the refusal" (field r "loaded") '("count-up")))
  (let ((r (run "(take-k 3 '(1))")))
    (assert-true "an error while it runs is a runtime error" (refused? r "Runtime error"))
    (assert-equal "that names what was loaded" (field r "loaded") '("take-k")))
  (let ((r (run "(vector-ref (vector 1) 5)")))
    (assert-equal "with the message Chez gives" (field r "error") "Runtime error: ~s is not a valid index for ~s")
    (assert-equal "and the program" (field r "code") "(vector-ref (vector 1) 5)"))

  (display "\nTest 23: string-contains in the sandbox\n")
  (assert-equal "finds the start and the end, and what is absent is #f"
                (field (run "(map (lambda (s) (string-contains \"abc\" s)) '(\"a\" \"c\" \"d\" \"abcd\"))") "result")
                "(0 2 #f #f)"))

;; =========================================================================
;; Results too long to show
;; =========================================================================

;; Each step doubles what it takes to write the value, in one new pair.
(define dag "(define (dag n) (if (<= n 0) '() (let ((x (dag (- n 1)))) (cons x x)))) ")

(define (run-long-result-tests)
  (define too-long "Runtime error: the result is too long to show, over about 100000 characters")
  (define (run code)
    (call-with-port (open-string-input-port
                     ((tool-handler (scheme-eval-tool)) (vector (cons "code" code))))
      json-read))
  (define (result code) (json-ref (run code) "result" #f))
  (define (failure code) (json-ref (run code) "error" #f))
  ;; The megabytes that running code in the tool takes.
  (define (megabytes code)
    (let ((before (sstats-bytes (statistics))))
      (run code)
      (quotient (- (sstats-bytes (statistics)) before) 1000000)))
  ;; Writing 2 to this power out takes 2100 MB.
  (define huge "(expt 2 3000000)")

  (display "\n=== results too long to show ===\n\n")

  (display "Test 24: a small value that is long to write\n")
  (let ((r (run (string-append dag "(dag 20)"))))
    (assert-equal "is an error" (json-ref r "error" #f) too-long)
    (assert-equal "beside the program" (json-ref r "code" #f) (string-append dag "(dag 20)"))
    (assert-equal "with no result" (json-ref r "result" #f) #f))
  (assert-equal "one that fits is shown" (result (string-append dag "(dag 2)")) "((()) ())")
  (assert-equal "printed by the program it runs out of time"
                (failure (string-append dag "(display (dag 60)) 1")) "Runtime error: execution timed out")

  (display "\nTest 25: the longest result shown\n")
  (let ((quoted (lambda (n) (string-append "'" (make-string n #\a)))))
    (assert-equal "is 100000 characters" (string-length (or (result (quoted 100000)) "")) 100000)
    (assert-equal "and no more" (failure (quoted 100001)) too-long))

  (display "\nTest 26: a huge exact number is not written to find its length\n")
  (for-each
   (lambda (code)
     (assert-equal (string-append code " is an error") (failure code) too-long)
     (assert-true "found without the write" (< (megabytes code) 1000)))
   (list huge
         (string-append "(- " huge ")")
         (string-append "(/ 1 " huge ")")
         (string-append "(/ " huge " 3)")
         (string-append "(sqrt (- " "(expt 2 6000000)" "))")
         (string-append "(+ (sqrt -1) " huge ")")
         (string-append "(list 1 " huge ")")))
  (assert-equal "one that fits is shown" (string-length (or (result "(expt 2 300000)") "")) 90309))

;; =========================================================================
;; Run all tests
;; =========================================================================

(run-safety-tests)
(run-checker-exit-tests)
(run-eval-tool-tests)
(run-recalled-tests)
(run-long-result-tests)

(newline)
(display "=== Results: ")
(display pass-count)
(display " passed, ")
(display fail-count)
(display " failed ===\n")
(when (> fail-count 0)
  (exit 1))
