;; test-util.ss
;; Tests for (scheme-agent util).
;;
;; Usage:
;;   scheme --libdirs scheme-agent/src:<packrat-ext-path>:<packrat-examples-path> --program scheme-agent/src/tests/test-util.ss

(import (chezscheme)
        (scheme-agent util)
        (tests test-utils))

(define (run-tests)
  (display "=== scheme-agent util tests ===\n\n")

  ;; -----------------------------------------------------------------------
  ;; Test 1: string-join
  ;; -----------------------------------------------------------------------
  (display "Test 1: string-join\n")
  (assert-equal "join empty list" (string-join '() ",") "")
  (assert-equal "join single" (string-join '("hello") ",") "hello")
  (assert-equal "join multiple" (string-join '("a" "b" "c") ", ") "a, b, c")
  (assert-equal "join with empty sep" (string-join '("x" "y") "") "xy")
  (assert-equal "join with empty strings" (string-join '("" "" "") ",") ",,")

  ;; -----------------------------------------------------------------------
  ;; Test 2: string-trim-right-newline
  ;; -----------------------------------------------------------------------
  (display "\nTest 2: string-trim-right-newline\n")
  (assert-equal "no trailing newline" (string-trim-right-newline "hello") "hello")
  (assert-equal "trailing LF" (string-trim-right-newline "hello\n") "hello")
  (assert-equal "trailing CRLF" (string-trim-right-newline "hello\r\n") "hello")
  (assert-equal "multiple trailing newlines" (string-trim-right-newline "hello\n\n\n") "hello")
  (assert-equal "empty string" (string-trim-right-newline "") "")
  (assert-equal "only newlines" (string-trim-right-newline "\n\n") "")
  (assert-equal "internal newlines preserved" (string-trim-right-newline "a\nb\n") "a\nb")

  ;; -----------------------------------------------------------------------
  ;; Test 3: shell-quote
  ;; -----------------------------------------------------------------------
  (display "\nTest 3: shell-quote\n")
  (assert-equal "simple string" (shell-quote "hello") "'hello'")
  (assert-equal "string with spaces" (shell-quote "hello world") "'hello world'")
  (assert-equal "empty string" (shell-quote "") "''")
  (assert-equal "string with single quote"
                (shell-quote "it's")
                "'it'\\''s'")
  (assert-equal "string with multiple quotes"
                (shell-quote "a'b'c")
                "'a'\\''b'\\''c'")
  (assert-equal "string with special chars"
                (shell-quote "$(rm -rf /)")
                "'$(rm -rf /)'")

  ;; -----------------------------------------------------------------------
  ;; Test 4: read-all-string
  ;; -----------------------------------------------------------------------
  (display "\nTest 4: read-all-string\n")
  (assert-equal "read from string port"
                (read-all-string (open-string-input-port "hello world"))
                "hello world")
  (assert-equal "read empty port"
                (read-all-string (open-string-input-port ""))
                "")
  (assert-equal "read with newlines"
                (read-all-string (open-string-input-port "line1\nline2\n"))
                "line1\nline2\n")
  (assert-equal "read with unicode"
                (read-all-string (open-string-input-port "hello \x3BB;"))
                "hello \x3BB;")

  (test-exit))

(run-tests)
