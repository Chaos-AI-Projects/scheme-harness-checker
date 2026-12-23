;; test-tool-registry.ss
;; Tests for (scheme-agent tool-registry).
;;
;; Usage:
;;   scheme --libdirs ../src:<packrat-ext-path>:<packrat-examples-path> --program test-tool-registry.ss

(import (chezscheme)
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

;; Helper: check if a string contains a substring
(define (string-contains haystack needle)
  (let ((hlen (string-length haystack))
        (nlen (string-length needle)))
    (let loop ((i 0))
      (cond
        ((> (+ i nlen) hlen) #f)
        ((string=? (substring haystack i (+ i nlen)) needle) #t)
        (else (loop (+ i 1)))))))

(define (run-tests)
  (display "=== scheme-agent tool-registry tests ===\n\n")

  ;; -----------------------------------------------------------------------
  ;; Test 1: make-tool and accessors
  ;; -----------------------------------------------------------------------
  (display "Test 1: make-tool and accessors\n")
  (let ((tool (make-tool "greet"
                         "Say hello to someone"
                         (vector (cons "type" "object")
                                 (cons "properties"
                                       (vector (cons "name"
                                                     (vector (cons "type" "string")))))
                                 (cons "required" (list "name")))
                         (lambda (input)
                           (string-append "Hello, "
                                          (json-ref input "name") "!")))))
    (assert-equal "tool name" (tool-name tool) "greet")
    (assert-equal "tool description" (tool-description tool) "Say hello to someone")
    (assert-true "tool input-schema is vector" (vector? (tool-input-schema tool)))
    (assert-true "tool handler is procedure" (procedure? (tool-handler tool))))

  ;; -----------------------------------------------------------------------
  ;; Test 2: tool->definition produces valid Anthropic format
  ;; -----------------------------------------------------------------------
  (display "\nTest 2: tool->definition\n")
  (let* ((tool (make-tool "add"
                          "Add two numbers"
                          (vector (cons "type" "object")
                                  (cons "properties"
                                        (vector (cons "a" (vector (cons "type" "number")))
                                                (cons "b" (vector (cons "type" "number")))))
                                  (cons "required" (list "a" "b")))
                          (lambda (input)
                            (number->string
                             (+ (json-ref input "a") (json-ref input "b"))))))
         (defn (tool->definition tool)))
    (assert-equal "definition name" (json-ref defn "name") "add")
    (assert-equal "definition description" (json-ref defn "description") "Add two numbers")
    (let ((schema (json-ref defn "input_schema")))
      (assert-equal "schema type" (json-ref schema "type") "object")
      (assert-true "schema has properties" (vector? (json-ref schema "properties")))))

  ;; -----------------------------------------------------------------------
  ;; Test 3: dispatch-tool-call with matching tool
  ;; -----------------------------------------------------------------------
  (display "\nTest 3: dispatch-tool-call with matching tool\n")
  (let* ((echo-tool (make-tool "echo"
                               "Echo input"
                               (vector (cons "type" "object")
                                       (cons "properties"
                                             (vector (cons "text"
                                                           (vector (cons "type" "string")))))
                                       (cons "required" (list "text")))
                               (lambda (input) (json-ref input "text"))))
         (tools (list echo-tool))
         (result (dispatch-tool-call tools "echo"
                                     (vector (cons "text" "hello world")))))
    (assert-equal "dispatch returns handler result" result "hello world"))

  ;; -----------------------------------------------------------------------
  ;; Test 4: dispatch-tool-call with unknown tool
  ;; -----------------------------------------------------------------------
  (display "\nTest 4: dispatch-tool-call with unknown tool\n")
  (let ((tools (list (make-tool "known" "A known tool"
                                (vector (cons "type" "object"))
                                (lambda (input) "ok")))))
    (guard (exn
            (#t (assert-true "error raised for unknown tool" #t)
                (assert-true "error message mentions tool name"
                             (string-contains (condition-message exn) "unknown_tool"))))
      (dispatch-tool-call tools "unknown_tool" (vector))
      (assert-true "expected error for unknown tool but none raised" #f)))

  ;; -----------------------------------------------------------------------
  ;; Test 5: dispatch-tool-call catches handler exceptions
  ;; -----------------------------------------------------------------------
  (display "\nTest 5: dispatch-tool-call with failing handler\n")
  (let* ((bad-tool (make-tool "boom"
                              "Tool that fails"
                              (vector (cons "type" "object"))
                              (lambda (input) (error 'boom "something broke"))))
         (tools (list bad-tool)))
    (guard (exn
            (#t (assert-true "error raised for failing handler" #t)))
      (dispatch-tool-call tools "boom" (vector))
      (assert-true "expected error for failing handler but none raised" #f)))

  ;; -----------------------------------------------------------------------
  ;; Test 6: dispatch-tool-calls processes multiple tool_use blocks
  ;; -----------------------------------------------------------------------
  (display "\nTest 6: dispatch-tool-calls with multiple blocks\n")
  (let* ((upper-tool (make-tool "upper"
                                "Uppercase a string"
                                (vector (cons "type" "object")
                                        (cons "properties"
                                              (vector (cons "text"
                                                            (vector (cons "type" "string"))))))
                                (lambda (input)
                                  (string-upcase (json-ref input "text")))))
         (lower-tool (make-tool "lower"
                                "Lowercase a string"
                                (vector (cons "type" "object")
                                        (cons "properties"
                                              (vector (cons "text"
                                                            (vector (cons "type" "string"))))))
                                (lambda (input)
                                  (string-downcase (json-ref input "text")))))
         (tools (list upper-tool lower-tool))
         (tool-use-blocks
          (list (vector (cons "type" "tool_use")
                        (cons "id" "call_1")
                        (cons "name" "upper")
                        (cons "input" (vector (cons "text" "hello"))))
                (vector (cons "type" "tool_use")
                        (cons "id" "call_2")
                        (cons "name" "lower")
                        (cons "input" (vector (cons "text" "WORLD"))))))
         (results (dispatch-tool-calls tools tool-use-blocks)))
    (assert-equal "two results returned" (length results) 2)
    (let ((r1 (car results))
          (r2 (cadr results)))
      (assert-equal "first result type" (json-ref r1 "type") "tool_result")
      (assert-equal "first result id" (json-ref r1 "tool_use_id") "call_1")
      (assert-equal "first result content" (json-ref r1 "content") "HELLO")
      (assert-equal "second result content" (json-ref r2 "content") "world")))

  ;; -----------------------------------------------------------------------
  ;; Test 7: dispatch-tool-calls with error in one tool
  ;; -----------------------------------------------------------------------
  (display "\nTest 7: dispatch-tool-calls with error in one tool\n")
  (let* ((ok-tool (make-tool "ok"
                             "Always succeeds"
                             (vector (cons "type" "object"))
                             (lambda (input) "fine")))
         (bad-tool (make-tool "fail"
                              "Always fails"
                              (vector (cons "type" "object"))
                              (lambda (input) (error 'fail "broken"))))
         (tools (list ok-tool bad-tool))
         (tool-use-blocks
          (list (vector (cons "type" "tool_use")
                        (cons "id" "call_ok")
                        (cons "name" "ok")
                        (cons "input" (vector)))
                (vector (cons "type" "tool_use")
                        (cons "id" "call_fail")
                        (cons "name" "fail")
                        (cons "input" (vector)))))
         (results (dispatch-tool-calls tools tool-use-blocks)))
    (assert-equal "two results returned" (length results) 2)
    (let ((r1 (car results))
          (r2 (cadr results)))
      (assert-equal "ok result content" (json-ref r1 "content") "fine")
      ;; The failing tool should produce an is_error result
      (assert-true "fail result has is_error"
                   (json-ref r2 "is_error" #f))
      (assert-true "fail result content mentions error"
                   (string-contains (json-ref r2 "content") "broken"))))

  ;; -----------------------------------------------------------------------
  ;; Test 8: tool handler that returns non-string is coerced
  ;; -----------------------------------------------------------------------
  (display "\nTest 8: handler returning number is coerced to string\n")
  (let* ((num-tool (make-tool "compute"
                              "Returns a number"
                              (vector (cons "type" "object"))
                              (lambda (input) 42)))
         (tools (list num-tool))
         (blocks (list (vector (cons "type" "tool_use")
                               (cons "id" "call_num")
                               (cons "name" "compute")
                               (cons "input" (vector)))))
         (results (dispatch-tool-calls tools blocks)))
    (assert-equal "one result returned" (length results) 1)
    (assert-true "result content is a string"
                 (string? (json-ref (car results) "content"))))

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
