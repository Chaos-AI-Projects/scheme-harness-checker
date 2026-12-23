;; test-llm-client.ss
;; Tests for (scheme-agent llm-client) — hits Ollama at http://127.0.0.1:11434.
;;
;; Usage:
;;   scheme --libdirs ../src:<packrat-ext-path>:<packrat-examples-path> --program test-llm-client.ss
;;
;; Requires a running Ollama instance with qwen3.5:latest model.

(import (chezscheme)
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

(define test-client
  (make-llm-client "qwen3.5:latest"
                   "http://127.0.0.1:11434"
                   "dummy"
                   0))

(define (run-tests)
  (display "=== scheme-agent LLM client tests ===\n\n")

  ;; -----------------------------------------------------------------------
  ;; Unit tests: message construction and JSON serialization
  ;; -----------------------------------------------------------------------
  (display "Test 1: Message construction and serialization\n")
  (let ((msg (make-message "user" "Hello, world!")))
    (assert-equal "message role" (json-ref msg "role") "user")
    (assert-equal "message content" (json-ref msg "content") "Hello, world!")
    ;; Round-trip through JSON
    (let* ((json-str (call-with-string-output-port
                      (lambda (p) (json-write msg p))))
           (parsed (json-read (open-string-input-port json-str))))
      (assert-equal "round-trip role" (json-ref parsed "role") "user")
      (assert-equal "round-trip content" (json-ref parsed "content") "Hello, world!")))

  ;; Test tool result construction
  (display "\nTest 2: Tool result message construction\n")
  (let* ((tr (make-tool-result "tool_123" "The weather is sunny."))
         (msg (make-tool-result-message (list tr))))
    (assert-equal "tool result type" (json-ref tr "type") "tool_result")
    (assert-equal "tool result id" (json-ref tr "tool_use_id") "tool_123")
    (assert-equal "tool result content" (json-ref tr "content") "The weather is sunny.")
    (assert-equal "message role" (json-ref msg "role") "user")
    (assert-true "message content is list" (list? (json-ref msg "content"))))

  ;; Test tool definition construction
  (display "\nTest 3: Tool definition construction\n")
  (let ((tool (make-tool-definition
               "get_weather"
               "Get the current weather for a location"
               (vector (cons "type" "object")
                       (cons "properties"
                             (vector (cons "location"
                                           (vector (cons "type" "string")
                                                   (cons "description" "City name")))))
                       (cons "required" (list "location"))))))
    (assert-equal "tool name" (json-ref tool "name") "get_weather")
    (assert-equal "tool description" (json-ref tool "description")
                  "Get the current weather for a location")
    (let ((schema (json-ref tool "input_schema")))
      (assert-equal "schema type" (json-ref schema "type") "object")))

  ;; Test json-ref with default
  (display "\nTest 4: json-ref with default values\n")
  (let ((obj (vector (cons "a" 1) (cons "b" 2))))
    (assert-equal "existing key" (json-ref obj "a") 1)
    (assert-equal "default for missing key" (json-ref obj "c" 42) 42))

  ;; -----------------------------------------------------------------------
  ;; Integration tests: talk to Ollama
  ;; -----------------------------------------------------------------------
  (display "\nTest 5: Simple chat with Ollama (qwen3.5:latest)\n")
  (guard (exn
          (#t (set! fail-count (+ fail-count 1))
              (display "  FAIL: exception raised: ")
              (display (condition-message exn))
              (newline)))
    (let* ((messages (list (make-message "user" "Reply with exactly the word 'hello' and nothing else. Do not think.")))
           (resp (llm-chat test-client messages)))
      (assert-true "response is a vector" (vector? resp))
      (let ((content (response-content resp))
            (stop-reason (response-stop-reason resp))
            (usage (response-usage resp)))
        (assert-true "content is a list" (list? content))
        (assert-true "content is non-empty" (> (length content) 0))
        (assert-true "stop_reason is a string" (string? stop-reason))
        ;; Check first content block
        (let ((block (car content)))
          (assert-true "block is a vector" (vector? block))
          (let ((block-type (content-block-type block)))
            (assert-true "block type is text or thinking"
                         (or (string=? block-type "text")
                             (string=? block-type "thinking"))))))))

  ;; Integration test: chat with tools
  (display "\nTest 6: Chat with tools (qwen3.5:latest)\n")
  (guard (exn
          (#t (set! fail-count (+ fail-count 1))
              (display "  FAIL: exception raised: ")
              (display (condition-message exn))
              (newline)))
    (let* ((tool (make-tool-definition
                  "get_weather"
                  "Get the current weather for a location"
                  (vector (cons "type" "object")
                          (cons "properties"
                                (vector (cons "location"
                                              (vector (cons "type" "string")
                                                      (cons "description" "The city name")))))
                          (cons "required" (list "location")))))
           (messages (list (make-message "user" "What is the weather in Tokyo? Use the get_weather tool. Do not think.")))
           (resp (llm-chat-with-tools test-client messages (list tool))))
      (assert-true "response is a vector" (vector? resp))
      (let ((content (response-content resp))
            (stop-reason (response-stop-reason resp)))
        (assert-true "content is a list" (list? content))
        (assert-true "content is non-empty" (> (length content) 0))
        ;; Look for a tool_use block in content
        (let ((tool-use-blocks
               (filter (lambda (block)
                         (and (vector? block)
                              (string=? (content-block-type block) "tool_use")))
                       content)))
          (assert-true "has tool_use block" (> (length tool-use-blocks) 0))
          (when (> (length tool-use-blocks) 0)
            (let ((tb (car tool-use-blocks)))
              (assert-equal "tool name is get_weather"
                            (content-block-tool-name tb) "get_weather")
              (assert-true "tool id is a string"
                           (string? (content-block-tool-id tb)))
              (assert-true "tool input is a vector"
                           (vector? (content-block-tool-input tb)))))))))

  ;; -----------------------------------------------------------------------
  ;; Error-path tests
  ;; -----------------------------------------------------------------------
  (display "\nTest 7: HTTP failure — bad endpoint\n")
  (let ((bad-client (make-llm-client "qwen3.5:latest"
                                      "http://127.0.0.1:19999"
                                      "dummy"
                                      0)))
    (guard (exn
            (#t
             (let ((msg (condition-message exn)))
               (assert-true "error raised for bad endpoint" #t)
               (assert-true "error message is a string" (string? msg)))))
      (llm-chat bad-client (list (make-message "user" "hello")))
      ;; If we reach here, no error was raised — that's a failure
      (assert-true "expected error for bad endpoint but none raised" #f)))

  (display "\nTest 8: API error — invalid model\n")
  (let ((bad-model-client (make-llm-client "nonexistent-model-xyz"
                                            "http://127.0.0.1:11434"
                                            "dummy"
                                            0)))
    (guard (exn
            (#t
             (let ((msg (condition-message exn)))
               (assert-true "error raised for invalid model" #t)
               (assert-true "error message is a string" (string? msg)))))
      (llm-chat bad-model-client (list (make-message "user" "hello")))
      ;; If we reach here, no error was raised — that's a failure
      (assert-true "expected error for invalid model but none raised" #f)))

  ;; -----------------------------------------------------------------------
  ;; max-tokens parameter test
  ;; -----------------------------------------------------------------------
  (display "\nTest 9: llm-chat with explicit max-tokens\n")
  (guard (exn
          (#t (set! fail-count (+ fail-count 1))
              (display "  FAIL: exception raised: ")
              (display (condition-message exn))
              (newline)))
    (let* ((messages (list (make-message "user" "Reply with exactly the word 'ok' and nothing else. Do not think.")))
           (resp (llm-chat test-client messages 256)))
      (assert-true "response with custom max-tokens is a vector" (vector? resp))
      (let ((content (response-content resp)))
        (assert-true "content is non-empty" (> (length content) 0)))))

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
