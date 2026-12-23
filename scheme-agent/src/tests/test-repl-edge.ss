;; test-repl-edge.ss
;; Additional tests for (scheme-agent repl) -- edge cases and command coverage.
;;
;; Usage:
;;   scheme --libdirs scheme-agent/src:<packrat-ext-path>:<packrat-examples-path> --program scheme-agent/src/tests/test-repl-edge.ss

(import (chezscheme)
        (scheme-agent repl)
        (tests test-utils))

(define (run-tests)
  (display "=== scheme-agent repl edge case tests ===\n\n")

  ;; -----------------------------------------------------------------------
  ;; Test 1: parse-command -- all slash commands
  ;; -----------------------------------------------------------------------
  (display "Test 1: parse-command all commands\n")
  (let-values (((cmd arg) (parse-command "/clear")))
    (assert-equal "clear command" cmd "clear")
    (assert-equal "clear arg" arg ""))
  (let-values (((cmd arg) (parse-command "/history")))
    (assert-equal "history command" cmd "history")
    (assert-equal "history arg" arg ""))
  (let-values (((cmd arg) (parse-command "/unknown")))
    (assert-equal "unknown command parsed" cmd "unknown")
    (assert-equal "unknown arg" arg ""))

  ;; -----------------------------------------------------------------------
  ;; Test 2: parse-command -- edge cases
  ;; -----------------------------------------------------------------------
  (display "\nTest 2: parse-command edge cases\n")
  ;; Slash only
  (let-values (((cmd arg) (parse-command "/")))
    (assert-equal "slash only gives empty cmd" cmd "")
    (assert-equal "slash only arg" arg ""))
  ;; Slash with spaces after command
  (let-values (((cmd arg) (parse-command "/save   lots  of  spaces  ")))
    (assert-equal "cmd with extra spaces" cmd "save")
    (assert-equal "arg trimmed" arg "lots  of  spaces"))
  ;; Empty input
  (let-values (((cmd arg) (parse-command "")))
    (assert-equal "empty string not cmd" cmd #f)
    (assert-equal "empty string returned" arg ""))
  ;; Input starting with space then slash
  (let-values (((cmd arg) (parse-command " /quit")))
    (assert-equal "leading space not cmd" cmd #f)
    (assert-equal "leading space input preserved" arg " /quit"))

  ;; -----------------------------------------------------------------------
  ;; Test 3: parse-cli-args -- edge cases
  ;; -----------------------------------------------------------------------
  (display "\nTest 3: parse-cli-args edge cases\n")
  ;; Single orphan arg (odd number)
  (let ((args (parse-cli-args '("--model" "gpt-4" "orphan"))))
    (assert-equal "last orphan ignored, model set"
                  (cdr (assoc "model" args)) "gpt-4"))
  ;; Non-flag arg
  (let ((args (parse-cli-args '("not-a-flag" "value"))))
    ;; Should skip non-flag, defaults preserved
    (assert-equal "defaults preserved with non-flag"
                  (cdr (assoc "model" args)) "qwen3.5:latest"))
  ;; Override same key twice
  (let ((args (parse-cli-args '("--model" "first" "--model" "second"))))
    (assert-equal "last value wins" (cdr (assoc "model" args)) "second"))

  ;; -----------------------------------------------------------------------
  ;; Test 4: help-text completeness
  ;; -----------------------------------------------------------------------
  (display "\nTest 4: help-text completeness\n")
  (let ((text (help-text)))
    ;; The commands of the deleted conversation went with it.
    (for-each (lambda (c) (assert-true (string-append "does not offer " c)
                                       (not (string-contains text c))))
              '("/save" "/load" "/clear" "/history"))
    (assert-true "contains /help" (string-contains text "/help"))
    (assert-true "contains /quit" (string-contains text "/quit"))
    (assert-true "contains multi-line info" (string-contains text "multi-line")))

  ;; -----------------------------------------------------------------------
  ;; Test 5: default-system-prompt content
  ;; -----------------------------------------------------------------------
  (display "\nTest 5: default-system-prompt content\n")
  (let ((prompt (default-system-prompt)))
    (assert-true "mentions rest_api_call" (string-contains prompt "rest_api_call"))
    (assert-true "mentions execute_scheme_code" (string-contains prompt "execute_scheme_code"))
    (assert-true "mentions Chez Scheme" (string-contains prompt "Chez Scheme")))

  (test-exit))

(run-tests)
