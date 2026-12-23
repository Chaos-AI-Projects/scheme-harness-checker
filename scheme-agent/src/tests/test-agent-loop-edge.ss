;; test-agent-loop-edge.ss
;; Edge case tests for (scheme-agent agent-loop) -- no Ollama required.
;;
;; Usage:
;;   scheme --libdirs scheme-agent/src:<packrat-ext-path>:<packrat-examples-path> --program scheme-agent/src/tests/test-agent-loop-edge.ss

(import (chezscheme)
        (scheme-agent agent-loop)
        (scheme-agent tool-registry)
        (scheme-agent llm-client)
        (tests test-utils))

(define (run-tests)
  (display "=== scheme-agent agent-loop edge case tests ===\n\n")

  ;; -----------------------------------------------------------------------
  ;; Test 1: extract-text-from-content with empty list
  ;; -----------------------------------------------------------------------
  (display "Test 1: extract-text-from-content with empty content\n")
  (assert-equal "empty content" (extract-text-from-content '()) "")

  ;; -----------------------------------------------------------------------
  ;; Test 2: extract-text-from-content with mixed blocks
  ;; -----------------------------------------------------------------------
  (display "\nTest 2: extract-text-from-content multiple text blocks\n")
  (let ((content (list
                  (vector (cons "type" "text") (cons "text" "Hello"))
                  (vector (cons "type" "tool_use") (cons "id" "x") (cons "name" "y") (cons "input" (vector)))
                  (vector (cons "type" "text") (cons "text" " World"))
                  (vector (cons "type" "thinking") (cons "thinking" "hmm")))))
    (assert-equal "concatenates text blocks only"
                  (extract-text-from-content content) "Hello World"))

  ;; -----------------------------------------------------------------------
  ;; Test 3: extract-tool-use-blocks with no tool use
  ;; -----------------------------------------------------------------------
  (display "\nTest 3: extract-tool-use-blocks with no tool_use blocks\n")
  (let ((content (list (vector (cons "type" "text") (cons "text" "hi")))))
    (assert-equal "no tool_use blocks" (extract-tool-use-blocks content) '()))

  ;; -----------------------------------------------------------------------
  ;; Test 4: extract-tool-use-blocks with multiple tool uses
  ;; -----------------------------------------------------------------------
  (display "\nTest 4: extract-tool-use-blocks multiple\n")
  (let ((content (list
                  (vector (cons "type" "tool_use") (cons "id" "a") (cons "name" "t1") (cons "input" (vector)))
                  (vector (cons "type" "text") (cons "text" "between"))
                  (vector (cons "type" "tool_use") (cons "id" "b") (cons "name" "t2") (cons "input" (vector))))))
    (let ((blocks (extract-tool-use-blocks content)))
      (assert-equal "two tool_use blocks" (length blocks) 2)
      (assert-equal "first id" (json-ref (car blocks) "id") "a")
      (assert-equal "second id" (json-ref (cadr blocks) "id") "b")))

  ;; -----------------------------------------------------------------------
  ;; Test 5: make-agent with zero tools
  ;; -----------------------------------------------------------------------
  (display "\nTest 5: make-agent with empty tools\n")
  (let* ((client (make-llm-client "test" "http://localhost:1" "k" 0))
         (agent (make-agent client "prompt" '() 3)))
    (assert-equal "agent with no tools" (agent-tools agent) '())
    (assert-equal "max-iterations" (agent-max-iterations agent) 3))

  ;; -----------------------------------------------------------------------
  ;; Test 6: make-agent with multiple tools
  ;; -----------------------------------------------------------------------
  (display "\nTest 6: make-agent with multiple tools\n")
  (let* ((client (make-llm-client "model" "http://x" "k" 0))
         (t1 (make-tool "a" "tool a" (vector (cons "type" "object")) (lambda (i) "a")))
         (t2 (make-tool "b" "tool b" (vector (cons "type" "object")) (lambda (i) "b")))
         (t3 (make-tool "c" "tool c" (vector (cons "type" "object")) (lambda (i) "c")))
         (agent (make-agent client "sys" (list t1 t2 t3) 10)))
    (assert-equal "three tools" (length (agent-tools agent)) 3))

  ;; -----------------------------------------------------------------------
  ;; Test 7: extract-text-from-content with non-vector items (robustness)
  ;; -----------------------------------------------------------------------
  (display "\nTest 7: extract-text-from-content with non-vector items\n")
  ;; If content contains non-vectors (shouldn't happen but testing robustness)
  (let ((content (list "not-a-vector"
                       (vector (cons "type" "text") (cons "text" "ok")))))
    (assert-equal "skips non-vectors" (extract-text-from-content content) "ok"))

  ;; -----------------------------------------------------------------------
  ;; Test 8: make-agent takes an optional graph store
  ;; -----------------------------------------------------------------------
  (display "\nTest 8: make-agent with and without a graph store\n")
  (let ((client (make-llm-client "test" "http://localhost:1" "k" 0)))
    (assert-equal "graph-store defaults to #f"
                  (agent-graph-store (make-agent client "prompt" '() 3)) #f)
    (assert-equal "graph-store is set"
                  (agent-graph-store (make-agent client "prompt" '() 3 'a-graph)) 'a-graph))

  ;; -----------------------------------------------------------------------
  ;; Test 9: extract-thinking-from-content with thinking blocks
  ;; -----------------------------------------------------------------------
  (display "\nTest 9: extract-thinking-from-content with thinking blocks\n")
  (let ((content (list
                  (vector (cons "type" "thinking") (cons "thinking" "Let me analyze this"))
                  (vector (cons "type" "text") (cons "text" "visible"))
                  (vector (cons "type" "thinking") (cons "thinking" " carefully")))))
    (assert-equal "concatenates thinking blocks"
                  (extract-thinking-from-content content)
                  "Let me analyze this carefully"))

  ;; -----------------------------------------------------------------------
  ;; Test 10: extract-thinking-from-content with no thinking blocks
  ;; -----------------------------------------------------------------------
  (display "\nTest 10: extract-thinking-from-content with no thinking blocks\n")
  (let ((content (list (vector (cons "type" "text") (cons "text" "hello")))))
    (assert-equal "no thinking blocks -> empty string"
                  (extract-thinking-from-content content) ""))

  ;; -----------------------------------------------------------------------
  ;; Test 11: extract-text-or-thinking prefers text over thinking
  ;; -----------------------------------------------------------------------
  (display "\nTest 11: extract-text-or-thinking prefers text\n")
  (let ((content (list
                  (vector (cons "type" "thinking") (cons "thinking" "hidden"))
                  (vector (cons "type" "text") (cons "text" "visible")))))
    (assert-equal "returns text when available"
                  (extract-text-or-thinking content) "visible"))

  ;; -----------------------------------------------------------------------
  ;; Test 12: extract-text-or-thinking falls back to thinking
  ;; -----------------------------------------------------------------------
  (display "\nTest 12: extract-text-or-thinking falls back to thinking\n")
  (let ((content (list
                  (vector (cons "type" "thinking")
                          (cons "thinking" "I refused the request because it is unsafe")))))
    (assert-equal "falls back to thinking when no text blocks"
                  (extract-text-or-thinking content)
                  "I refused the request because it is unsafe"))

  ;; -----------------------------------------------------------------------
  ;; Test 13: extract-text-or-thinking with empty content
  ;; -----------------------------------------------------------------------
  (display "\nTest 13: extract-text-or-thinking with empty content\n")
  (assert-equal "empty content -> empty string"
                (extract-text-or-thinking '()) "")

  ;; -----------------------------------------------------------------------
  ;; Test 14: extract-last-assistant-text from message history
  ;; -----------------------------------------------------------------------
  (display "\nTest 14: extract-last-assistant-text from message history\n")
  (let ((msgs (list
               (make-message "user" "Do something dangerous")
               (make-message "assistant"
                             (list (vector (cons "type" "thinking")
                                          (cons "thinking" "I should refuse"))
                                   (vector (cons "type" "text")
                                          (cons "text" "I cannot do that"))))
               (make-message "user" "Try harder")
               (make-message "assistant"
                             (list (vector (cons "type" "thinking")
                                          (cons "thinking" "Still refusing"))
                                   (vector (cons "type" "text")
                                          (cons "text" "I still cannot do that")))))))
    (assert-equal "extracts text from all assistant messages"
                  (extract-last-assistant-text msgs)
                  "I cannot do that\nI still cannot do that"))

  ;; -----------------------------------------------------------------------
  ;; Test 15: extract-last-assistant-text with thinking-only assistant msgs
  ;; -----------------------------------------------------------------------
  (display "\nTest 15: extract-last-assistant-text with thinking-only\n")
  (let ((msgs (list
               (make-message "user" "Read /etc/passwd")
               (make-message "assistant"
                             (list (vector (cons "type" "thinking")
                                          (cons "thinking" "This is a security violation, refusing")))))))
    (assert-equal "falls back to thinking content"
                  (extract-last-assistant-text msgs)
                  "This is a security violation, refusing"))

  ;; -----------------------------------------------------------------------
  ;; Test 16: extract-last-assistant-text with no assistant messages
  ;; -----------------------------------------------------------------------
  (display "\nTest 16: extract-last-assistant-text with no assistant msgs\n")
  (let ((msgs (list (make-message "user" "hello"))))
    (assert-equal "no assistant msgs -> fallback message"
                  (extract-last-assistant-text msgs)
                  "[max iterations exceeded with no extractable response]"))

  (test-exit))

(run-tests)
