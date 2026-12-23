;; test-sqlite-env.ss
;; SCHEME_AGENT_LIBSQLITE decides where libsqlite3 is loaded from.
;; sqlite.ss loads the library once per process, so this runs in its own
;; program: a failed load leaves nothing loaded, and the next open retries.
;;
;; Usage:
;;   scheme --libdirs src --program src/tests/test-sqlite-env.ss

(import (chezscheme)
        (scheme-agent sqlite)
        (tests test-utils))

(define (condition-text exn)
  (call-with-string-output-port
   (lambda (p)
     (when (message-condition? exn) (display (condition-message exn) p))
     (when (irritants-condition? exn)
       (for-each (lambda (x) (display " " p) (display x p))
                 (condition-irritants exn))))))

(define (run-tests)
  (display "=== scheme-agent sqlite loader tests ===\n\n")

  (display "Test 1: a set SCHEME_AGENT_LIBSQLITE is the only place tried\n")
  (putenv "SCHEME_AGENT_LIBSQLITE" "/nonexistent-dir/libsqlite3.so.0")
  (let ((exn (assert-raises "a bad path raises"
                            (lambda () (sqlite-open ":memory:")))))
    (assert-true "the error names the path it tried"
                 (and exn (string-contains
                           (condition-text exn)
                           "cannot load libsqlite3 from /nonexistent-dir/libsqlite3.so.0"))))

  (display "\nTest 2: an empty SCHEME_AGENT_LIBSQLITE means unset\n")
  (putenv "SCHEME_AGENT_LIBSQLITE" "")
  (let ((db (guard (e (#t #f)) (sqlite-open ":memory:"))))
    (assert-true "open finds libsqlite3 on its own" db)
    (when db
      (assert-equal "and the database answers"
                    (sqlite-query db "SELECT 1 + 1" '())
                    (list (vector 2)))
      (sqlite-close db)))

  (test-exit))

(run-tests)
