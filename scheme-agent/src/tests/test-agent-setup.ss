;; test-agent-setup.ss
;; Unit tests for (scheme-agent agent-setup) -- no Ollama required.
;; build-agent opens the graph memory and adds its tools and prompt text.
;; No network calls.
;;
;; Usage:
;;   scheme --libdirs scheme-agent/src:src:<packrat-ext-path>:<packrat-examples-path> \
;;     --program scheme-agent/src/tests/test-agent-setup.ss

(import (chezscheme)
        (scheme-agent agent-setup)
        (scheme-agent agent-loop)
        (scheme-agent graph-store)
        (scheme-agent llm-client)
        (scheme-agent sqlite)
        (scheme-agent tool-registry)
        (scheme-agent tools graph)
        (tests test-utils))

(define path "/tmp/scheme-agent-test-agent-setup.db")

(define (remove-db path)
  (for-each (lambda (p) (when (file-exists? p) (delete-file p)))
            (list path (string-append path "-wal") (string-append path "-shm"))))

(define (tool name)
  (make-tool name "t" (vector (cons "type" "object")) (lambda (i) "ok")))

(define client (make-llm-client "test-model" "http://localhost:1" "dummy" 0))
(define base-tools (list (tool "rest_api_call") (tool "execute_scheme_code")))
(define graph-tool-names '("memory_search" "memory_get" "memory_note"))

(define (build tools path) (build-agent client "system prompt" tools 7 path))

(display "=== scheme-agent agent-setup tests ===\n\n")

(display "Test 1: the agent gets a graph at the path given\n")
(remove-db path)
(let ((agent (build base-tools path)))
  (assert-true "the graph is open" (graph-store? (agent-graph-store agent)))
  (assert-true "its file exists" (file-exists? path))
  (assert-equal "base tools first, then the graph's"
                (map tool-name (agent-tools agent))
                (append '("rest_api_call" "execute_scheme_code") graph-tool-names))
  (assert-equal "the prompt gains the addendum" (agent-system-prompt agent)
                (string-append "system prompt\n\n" graph-tools-prompt-addendum))
  (assert-equal "max-iterations is passed on" (agent-max-iterations agent) 7)
  (assert-true "the client is passed on" (eq? (agent-client agent) client))
  (graph-store-add-node! (agent-graph-store agent) "note" "kept")
  (sqlite-close (graph-store-db (agent-graph-store agent))))
(assert-equal "a second agent at the path sees the first one's node"
              (graph-store-count (agent-graph-store (build '() path))) 1)

(display "\nTest 2: :memory: is a graph in memory, new for each agent\n")
(let ((agent (build '() ":memory:")))
  (graph-store-add-node! (agent-graph-store agent) "note" "gone at exit")
  (assert-equal "it holds the node" (graph-store-count (agent-graph-store agent)) 1)
  (assert-equal "only the graph tools" (map tool-name (agent-tools agent)) graph-tool-names)
  (assert-equal "another agent starts empty"
                (graph-store-count (agent-graph-store (build '() ":memory:"))) 0)
  (assert-true "no file is written" (not (file-exists? ":memory:"))))

(remove-db path)
(test-exit)
