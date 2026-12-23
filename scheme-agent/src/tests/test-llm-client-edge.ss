;; test-llm-client-edge.ss
;; Error path and edge case tests for (scheme-agent llm-client) -- no Ollama required.
;;
;; Usage:
;;   scheme --libdirs scheme-agent/src:<packrat-ext-path>:<packrat-examples-path> --program scheme-agent/src/tests/test-llm-client-edge.ss

(import (chezscheme)
        (scheme-agent llm-client)
        (tests test-utils))

(define (run-tests)
  (display "=== scheme-agent llm-client edge case tests ===\n\n")

  ;; -----------------------------------------------------------------------
  ;; Test 1: json-ref with valid key
  ;; -----------------------------------------------------------------------
  (display "Test 1: json-ref basic\n")
  (let ((obj (vector (cons "name" "alice") (cons "age" 30))))
    (assert-equal "string key lookup" (json-ref obj "name") "alice")
    (assert-equal "numeric value" (json-ref obj "age") 30))

  ;; -----------------------------------------------------------------------
  ;; Test 2: json-ref with missing key and default
  ;; -----------------------------------------------------------------------
  (display "\nTest 2: json-ref with default\n")
  (let ((obj (vector (cons "x" 1))))
    (assert-equal "missing key returns default" (json-ref obj "missing" "fallback") "fallback")
    (assert-equal "missing key returns #f default" (json-ref obj "nope" #f) #f))

  ;; -----------------------------------------------------------------------
  ;; Test 3: json-ref with missing key and no default raises error
  ;; -----------------------------------------------------------------------
  (display "\nTest 3: json-ref raises on missing key without default\n")
  (let ((obj (vector (cons "a" 1))))
    (let ((exn (assert-raises "missing key raises"
                              (lambda () (json-ref obj "nonexistent")))))
      (when exn
        (assert-true "error message present"
                     (string-contains (condition-message exn) "key not found")))))

  ;; -----------------------------------------------------------------------
  ;; Test 4: make-message constructs correct structure
  ;; -----------------------------------------------------------------------
  (display "\nTest 4: make-message structure\n")
  (let ((msg (make-message "user" "hello")))
    (assert-equal "role" (json-ref msg "role") "user")
    (assert-equal "content" (json-ref msg "content") "hello"))
  ;; With list content (blocks)
  (let ((msg (make-message "assistant"
                           (list (vector (cons "type" "text") (cons "text" "hi"))))))
    (assert-equal "role" (json-ref msg "role") "assistant")
    (assert-true "content is list" (list? (json-ref msg "content"))))

  ;; -----------------------------------------------------------------------
  ;; Test 5: make-tool-result structure
  ;; -----------------------------------------------------------------------
  (display "\nTest 5: make-tool-result structure\n")
  (let ((tr (make-tool-result "call_123" "result text")))
    (assert-equal "type" (json-ref tr "type") "tool_result")
    (assert-equal "tool_use_id" (json-ref tr "tool_use_id") "call_123")
    (assert-equal "content" (json-ref tr "content") "result text"))

  ;; -----------------------------------------------------------------------
  ;; Test 6: make-tool-result-message wraps in user message
  ;; -----------------------------------------------------------------------
  (display "\nTest 6: make-tool-result-message\n")
  (let* ((tr1 (make-tool-result "id1" "r1"))
         (tr2 (make-tool-result "id2" "r2"))
         (msg (make-tool-result-message (list tr1 tr2))))
    (assert-equal "role is user" (json-ref msg "role") "user")
    (assert-equal "content length" (length (json-ref msg "content")) 2))

  ;; -----------------------------------------------------------------------
  ;; Test 7: make-tool-definition structure
  ;; -----------------------------------------------------------------------
  (display "\nTest 7: make-tool-definition\n")
  (let ((td (make-tool-definition "fetch"
                                  "Fetch a URL"
                                  (vector (cons "type" "object")
                                          (cons "properties"
                                                (vector (cons "url" (vector (cons "type" "string")))))))))
    (assert-equal "name" (json-ref td "name") "fetch")
    (assert-equal "description" (json-ref td "description") "Fetch a URL")
    (assert-true "input_schema is vector" (vector? (json-ref td "input_schema"))))

  ;; -----------------------------------------------------------------------
  ;; Test 8: response accessors with minimal response
  ;; -----------------------------------------------------------------------
  (display "\nTest 8: response accessors\n")
  (let ((resp (vector (cons "id" "msg_1")
                      (cons "role" "assistant")
                      (cons "content" (list (vector (cons "type" "text") (cons "text" "hi"))))
                      (cons "stop_reason" "end_turn")
                      (cons "usage" (vector (cons "input_tokens" 10) (cons "output_tokens" 5))))))
    (assert-equal "response-id" (response-id resp) "msg_1")
    (assert-equal "response-role" (response-role resp) "assistant")
    (assert-equal "response-stop-reason" (response-stop-reason resp) "end_turn")
    (assert-true "response-content is list" (list? (response-content resp)))
    (assert-true "response-usage is vector" (vector? (response-usage resp))))

  ;; -----------------------------------------------------------------------
  ;; Test 9: content-block accessors
  ;; -----------------------------------------------------------------------
  (display "\nTest 9: content-block accessors\n")
  (let ((text-block (vector (cons "type" "text") (cons "text" "hello")))
        (tool-block (vector (cons "type" "tool_use")
                            (cons "id" "call_42")
                            (cons "name" "greet")
                            (cons "input" (vector (cons "name" "World"))))))
    (assert-equal "text block type" (content-block-type text-block) "text")
    (assert-equal "text block text" (content-block-text text-block) "hello")
    (assert-equal "tool block type" (content-block-type tool-block) "tool_use")
    (assert-equal "tool block name" (content-block-tool-name tool-block) "greet")
    (assert-equal "tool block id" (content-block-tool-id tool-block) "call_42")
    (assert-true "tool block input" (vector? (content-block-tool-input tool-block))))

  ;; -----------------------------------------------------------------------
  ;; Test 10: llm-chat with unreachable endpoint raises error
  ;; -----------------------------------------------------------------------
  (display "\nTest 10: llm-chat with unreachable endpoint\n")
  (let ((client (make-llm-client "test-model" "http://127.0.0.1:1" "key" 0)))
    (let ((exn (assert-raises "unreachable endpoint raises"
                              (lambda ()
                                (llm-chat client
                                          (list (make-message "user" "hi"))
                                          4096)))))
      (when exn
        (assert-true "error is a condition" (condition? exn)))))

  ;; -----------------------------------------------------------------------
  ;; Test 11: json-ref with symbol key
  ;; -----------------------------------------------------------------------
  (display "\nTest 11: json-ref with symbol key\n")
  (let ((obj (vector (cons "status" "ok"))))
    (assert-equal "symbol key works" (json-ref obj 'status) "ok"))

  ;; -----------------------------------------------------------------------
  ;; Test 12: build-request-body includes temperature from client
  ;; -----------------------------------------------------------------------
  (display "\nTest 12: build-request-body includes temperature\n")
  (let* ((client (make-llm-client "test-model" "http://localhost:11434" "key" 0))
         (messages (list (make-message "user" "hello")))
         (body (build-request-body client messages #f 4096)))
    (assert-equal "temperature present" (json-ref body "temperature" 'missing) 0)
    (assert-equal "model present" (json-ref body "model") "test-model"))

  ;; -----------------------------------------------------------------------
  ;; Test 13: build-request-body with non-zero temperature
  ;; -----------------------------------------------------------------------
  (display "\nTest 13: build-request-body with non-zero temperature\n")
  (let* ((client (make-llm-client "test-model" "http://localhost:11434" "key" 0.7))
         (messages (list (make-message "user" "hello")))
         (body (build-request-body client messages #f 4096)))
    (assert-equal "temperature is 0.7" (json-ref body "temperature" 'missing) 0.7))

  (test-exit))

(run-tests)
