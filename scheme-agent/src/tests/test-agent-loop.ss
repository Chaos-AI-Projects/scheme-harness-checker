;; test-agent-loop.ss
;; Tests for (scheme-agent agent-loop).
;;
;; Usage:
;;   scheme --libdirs ../src:<packrat-ext-path>:<packrat-examples-path> --program test-agent-loop.ss
;;
;; Unit tests use mock LLM responses. Integration tests require Ollama.

(import (chezscheme)
        (scheme-agent agent-loop)
        (scheme-agent tool-registry)
        (scheme-agent llm-client)
        (scheme-agent tools rest-api)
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
  (display "=== scheme-agent agent-loop tests ===\n\n")

  ;; -----------------------------------------------------------------------
  ;; Test 1: make-agent and accessors
  ;; -----------------------------------------------------------------------
  (display "Test 1: make-agent and accessors\n")
  (let* ((client (make-llm-client "test-model" "http://localhost:1234" "key" 0))
         (tool (make-tool "test" "A test tool"
                          (vector (cons "type" "object"))
                          (lambda (input) "ok")))
         (agent (make-agent client "You are helpful." (list tool) 5)))
    (assert-equal "agent system-prompt" (agent-system-prompt agent) "You are helpful.")
    (assert-equal "agent max-iterations" (agent-max-iterations agent) 5)
    (assert-equal "agent tools count" (length (agent-tools agent)) 1))

  ;; -----------------------------------------------------------------------
  ;; Test 2: extract-text-from-content gets text from content blocks
  ;; -----------------------------------------------------------------------
  (display "\nTest 2: extract-text-from-content\n")
  (let ((content (list (vector (cons "type" "thinking")
                               (cons "thinking" "Let me think..."))
                       (vector (cons "type" "text")
                               (cons "text" "Hello!"))
                       (vector (cons "type" "text")
                               (cons "text" " World.")))))
    (let ((text (extract-text-from-content content)))
      (assert-equal "extracts and joins text blocks" text "Hello! World.")))

  ;; -----------------------------------------------------------------------
  ;; Test 3: extract-text-from-content with no text blocks
  ;; -----------------------------------------------------------------------
  (display "\nTest 3: extract-text-from-content with no text blocks\n")
  (let ((content (list (vector (cons "type" "thinking")
                               (cons "thinking" "hmm")))))
    (let ((text (extract-text-from-content content)))
      (assert-equal "empty string when no text blocks" text "")))

  ;; -----------------------------------------------------------------------
  ;; Test 4: extract-tool-use-blocks filters correctly
  ;; -----------------------------------------------------------------------
  (display "\nTest 4: extract-tool-use-blocks\n")
  (let ((content (list (vector (cons "type" "text")
                               (cons "text" "Using tool..."))
                       (vector (cons "type" "tool_use")
                               (cons "id" "call_1")
                               (cons "name" "greet")
                               (cons "input" (vector (cons "name" "World"))))
                       (vector (cons "type" "thinking")
                               (cons "thinking" "...")))))
    (let ((blocks (extract-tool-use-blocks content)))
      (assert-equal "one tool_use block found" (length blocks) 1)
      (assert-equal "block name" (json-ref (car blocks) "name") "greet")))

  ;; -----------------------------------------------------------------------
  ;; Test 5: Integration test — agent-run with live Ollama and REST API tool
  ;; -----------------------------------------------------------------------
  (display "\nTest 5: Integration — agent-run with REST API tool (Ollama)\n")
  (guard (exn
          (#t (set! fail-count (+ fail-count 1))
              (display "  FAIL: exception raised: ")
              (display (condition-message exn))
              (newline)))
    (let* ((client (make-llm-client "qwen3.5:latest"
                                    "http://127.0.0.1:11434"
                                    "dummy"
                                    0))
           (agent (make-agent client
                              "You are a helpful assistant. Use the rest_api_call tool when asked to fetch data. Do not think."
                              (list (rest-api-tool))
                              5))
           (result (agent-run agent "What models are available on Ollama? Use the rest_api_call tool to GET http://127.0.0.1:11434/api/tags and tell me the model names.")))
      (assert-true "result is a string" (string? result))
      (assert-true "result is non-empty" (> (string-length result) 0))
      (display "  Agent response: ")
      (display (if (> (string-length result) 200)
                   (string-append (substring result 0 200) "...")
                   result))
      (newline)))

  ;; -----------------------------------------------------------------------
  ;; Test 6: agent-run with text-only response (no tool use)
  ;; -----------------------------------------------------------------------
  (display "\nTest 6: Integration — agent-run with text-only response\n")
  (guard (exn
          (#t (set! fail-count (+ fail-count 1))
              (display "  FAIL: exception raised: ")
              (display (condition-message exn))
              (newline)))
    (let* ((client (make-llm-client "qwen3.5:latest"
                                    "http://127.0.0.1:11434"
                                    "dummy"
                                    0))
           (agent (make-agent client
                              "You are helpful. Reply concisely. Do not think."
                              '()
                              3))
           (result (agent-run agent "Reply with exactly the word 'pong'.")))
      (assert-true "result is a string" (string? result))
      (assert-true "result is non-empty" (> (string-length result) 0))))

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
