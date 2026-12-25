;; test-repl.ss
;; Tests for (scheme-agent repl) -- command parsing and utility functions.
;;
;; Usage:
;;   scheme --libdirs ../src:<packrat-ext-path>:<packrat-examples-path> --program test-repl.ss

(import (chezscheme)
        (scheme-agent repl))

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

(define (run-tests)
  (display "=== scheme-agent repl tests ===\n\n")

  ;; -----------------------------------------------------------------------
  ;; Test 1: parse-command
  ;; -----------------------------------------------------------------------
  (display "Test 1: parse-command\n")
  (let-values (((cmd arg) (parse-command "/quit")))
    (assert-equal "quit command" cmd "quit")
    (assert-equal "quit arg" arg ""))
  (let-values (((cmd arg) (parse-command "/save myfile.json")))
    (assert-equal "save command" cmd "save")
    (assert-equal "save arg" arg "myfile.json"))
  (let-values (((cmd arg) (parse-command "/load  path/to/file.json ")))
    (assert-equal "load command" cmd "load")
    (assert-equal "load arg (trimmed)" arg "path/to/file.json"))
  (let-values (((cmd arg) (parse-command "hello world")))
    (assert-equal "not a command" cmd #f)
    (assert-equal "returns input" arg "hello world"))
  (let-values (((cmd arg) (parse-command "/help")))
    (assert-equal "help command" cmd "help")
    (assert-equal "help arg" arg ""))

  ;; -----------------------------------------------------------------------
  ;; Test 2: help-text
  ;; -----------------------------------------------------------------------
  (display "\nTest 2: help-text\n")
  (let ((text (help-text)))
    (assert-true "help contains /help" (string-contains text "/help"))
    (assert-true "help contains /quit" (string-contains text "/quit")))

  ;; -----------------------------------------------------------------------
  ;; Test 3: parse-cli-args
  ;; -----------------------------------------------------------------------
  (display "\nTest 3: parse-cli-args\n")
  (let ((args (parse-cli-args '("--model" "llama3:latest" "--endpoint" "http://localhost:1234"))))
    (assert-equal "model" (assoc "model" args) '("model" . "llama3:latest"))
    (assert-equal "endpoint" (assoc "endpoint" args) '("endpoint" . "http://localhost:1234")))
  (let ((args (parse-cli-args '("--max-iterations" "20" "--system-prompt" "/path/to/prompt.txt"))))
    (assert-equal "max-iterations" (assoc "max-iterations" args) '("max-iterations" . "20"))
    (assert-equal "system-prompt" (assoc "system-prompt" args) '("system-prompt" . "/path/to/prompt.txt")))
  ;; Default values
  (let ((args (parse-cli-args '())))
    (assert-equal "default model" (assoc "model" args) '("model" . "qwen3.5:latest"))
    (assert-equal "default endpoint" (assoc "endpoint" args) '("endpoint" . "http://127.0.0.1:11434"))
    (assert-equal "default max-iterations" (assoc "max-iterations" args) '("max-iterations" . "10"))
    (assert-equal "default graph-memory" (assoc "graph-memory" args) '("graph-memory" . ":memory:"))
    (assert-equal "default summaries" (assoc "summaries" args) '("summaries" . "on"))
    (assert-equal "default segment" (assoc "segment" args) '("segment" . "input")))

  ;; -----------------------------------------------------------------------
  ;; Test 4: default-system-prompt
  ;; -----------------------------------------------------------------------
  (display "\nTest 4: default-system-prompt\n")
  (let ((prompt (default-system-prompt)))
    (assert-true "prompt is non-empty string" (and (string? prompt) (> (string-length prompt) 0)))
    (assert-true "prompt mentions REST API" (string-contains prompt "REST"))
    (assert-true "prompt mentions Scheme" (string-contains prompt "Scheme")))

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
