;; test-sqlite.ss
;; Tests for (scheme-agent sqlite), the libsqlite3 FFI binding.
;; No Ollama required. Needs libsqlite3, found the way sqlite.ss documents.
;;
;; Usage:
;;   scheme --libdirs src --program src/tests/test-sqlite.ss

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
  (display "=== scheme-agent sqlite tests ===\n\n")

  (display "Test 1: exec, run and query round-trip text, integers and reals\n")
  (let ((db (sqlite-open ":memory:")))
    (sqlite-exec db "CREATE TABLE t (a TEXT, b INTEGER, c REAL)")
    (sqlite-run db "INSERT INTO t VALUES (?, ?, ?)" (list "héllo" 42 2.5))
    (sqlite-run db "INSERT INTO t VALUES (?, ?, ?)" (list "two" -7 0.125))
    (assert-equal "two rows come back in order with their types"
                  (sqlite-query db "SELECT a, b, c FROM t ORDER BY rowid" '())
                  (list (vector "héllo" 42 2.5) (vector "two" -7 0.125)))
    (assert-equal "a bound parameter filters the query"
                  (sqlite-query db "SELECT b FROM t WHERE a = ?" (list "two"))
                  (list (vector -7)))
    (assert-equal "NULL reads back as #f"
                  (sqlite-query db "SELECT NULL" '())
                  (list (vector #f)))
    (assert-equal "an empty result is the empty list"
                  (sqlite-query db "SELECT a FROM t WHERE b = 0" '())
                  '())
    (sqlite-close db))

  (display "\nTest 2: a BLOB round-trips byte for byte\n")
  (let ((db (sqlite-open ":memory:"))
        (blob (let ((bv (make-bytevector 3072)))
                (do ((i 0 (+ i 1))) ((= i 3072) bv)
                  (bytevector-u8-set! bv i (mod (* i 7) 256))))))
    (sqlite-exec db "CREATE TABLE b (v BLOB)")
    (sqlite-run db "INSERT INTO b VALUES (?)" (list blob))
    (sqlite-run db "INSERT INTO b VALUES (?)" (list (make-bytevector 0)))
    (let ((rows (sqlite-query db "SELECT v FROM b ORDER BY rowid" '())))
      (assert-true "3072-byte blob is equal after reading"
                   (equal? (vector-ref (car rows) 0) blob))
      (assert-equal "empty blob reads back as an empty bytevector"
                    (vector-ref (cadr rows) 0) (make-bytevector 0)))
    (sqlite-close db))

  (display "\nTest 3: SQL errors raise with SQLite's message\n")
  (let ((db (sqlite-open ":memory:")))
    (let ((exn (assert-raises "bad SQL raises"
                              (lambda () (sqlite-exec db "CREATE TABLEX nope")))))
      (assert-true "message carries sqlite3_errmsg text"
                   (and exn (string-contains (condition-text exn) "syntax error"))))
    (assert-raises "querying a missing table raises"
                   (lambda () (sqlite-query db "SELECT * FROM missing" '())))
    (sqlite-exec db "CREATE TABLE u (k TEXT PRIMARY KEY)")
    (sqlite-run db "INSERT INTO u VALUES (?)" (list "x"))
    (let ((exn (assert-raises "a constraint violation raises from sqlite-run"
                              (lambda () (sqlite-run db "INSERT INTO u VALUES (?)" (list "x"))))))
      (assert-true "message names the UNIQUE constraint"
                   (and exn (string-contains (condition-text exn) "UNIQUE"))))
    (assert-equal "the statement after an error still works"
                  (sqlite-query db "SELECT count(*) FROM u" '())
                  (list (vector 1)))
    (sqlite-close db))

  (display "\nTest 4: transactions commit on return and roll back on raise\n")
  (let ((db (sqlite-open ":memory:")))
    (sqlite-exec db "CREATE TABLE t (k TEXT)")
    (assert-equal "the thunk's value is returned"
                  (call-with-sqlite-transaction db
                    (lambda () (sqlite-run db "INSERT INTO t VALUES ('kept')" '()) 'ok))
                  'ok)
    (guard (exn (#t #f))
      (call-with-sqlite-transaction db
        (lambda ()
          (sqlite-run db "INSERT INTO t VALUES ('dropped')" '())
          (error 'test "boom"))))
    (assert-equal "only the committed row remains"
                  (sqlite-query db "SELECT k FROM t" '())
                  (list (vector "kept")))
    (assert-raises "the raise still reaches the caller"
                   (lambda ()
                     (call-with-sqlite-transaction db
                       (lambda () (error 'test "boom")))))
    (sqlite-close db))

  (display "\nTest 4b: transactions nest\n")
  (let ((db (sqlite-open ":memory:")))
    (sqlite-exec db "CREATE TABLE t (k TEXT)")
    (call-with-sqlite-transaction db
      (lambda ()
        (sqlite-run db "INSERT INTO t VALUES ('outer')" '())
        (guard (exn (#t #f))
          (call-with-sqlite-transaction db
            (lambda ()
              (sqlite-run db "INSERT INTO t VALUES ('inner-dropped')" '())
              (error 'test "boom"))))
        (call-with-sqlite-transaction db
          (lambda () (sqlite-run db "INSERT INTO t VALUES ('inner-kept')" '())))))
    (assert-equal "an inner raise undoes only the inner work"
                  (sqlite-query db "SELECT k FROM t ORDER BY k" '())
                  (list (vector "inner-kept") (vector "outer")))
    (guard (exn (#t #f))
      (call-with-sqlite-transaction db
        (lambda ()
          (call-with-sqlite-transaction db
            (lambda () (sqlite-run db "INSERT INTO t VALUES ('nested')" '())))
          (error 'test "boom"))))
    (assert-equal "an outer raise undoes the inner work it holds"
                  (sqlite-query db "SELECT count(*) FROM t WHERE k = 'nested'" '())
                  (list (vector 0)))
    (assert-equal "after the outer raise no transaction is left open"
                  (call-with-sqlite-transaction db (lambda () 'ok))
                  'ok)
    (sqlite-close db))

  (display "\nTest 5: FTS5 is available\n")
  (let ((db (sqlite-open ":memory:")))
    (sqlite-exec db "CREATE VIRTUAL TABLE f USING fts5(text)")
    (sqlite-run db "INSERT INTO f VALUES (?)" (list "KX-701 is the SQLite ticket"))
    (sqlite-run db "INSERT INTO f VALUES (?)" (list "unrelated words"))
    (assert-equal "MATCH finds the row"
                  (sqlite-query db "SELECT text FROM f WHERE f MATCH ?" (list "\"sqlite\""))
                  (list (vector "KX-701 is the SQLite ticket")))
    (sqlite-close db))

  (display "\nTest 6: a file database persists across open and close\n")
  (let ((path "/tmp/scheme-agent-sqlite-test.db"))
    (when (file-exists? path) (delete-file path))
    (let ((db (sqlite-open path)))
      (sqlite-exec db "CREATE TABLE t (k TEXT)")
      (sqlite-run db "INSERT INTO t VALUES (?)" (list "on disk"))
      (sqlite-close db))
    (assert-true "the database file has exactly the path given"
                 (file-exists? path))
    (let ((db (sqlite-open path)))
      (assert-equal "row survives reopening"
                    (sqlite-query db "SELECT k FROM t" '())
                    (list (vector "on disk")))
      (sqlite-close db))
    (delete-file path))

  (display "\nTest 7: edge values bind and read back exactly\n")
  (let ((db (sqlite-open ":memory:")))
    (assert-equal "a one-character text and a one-byte blob survive"
                  (sqlite-query db "SELECT ?, ?" (list "x" (bytevector 9)))
                  (list (vector "x" (bytevector 9))))
    (assert-equal "an inexact integer binds as a real"
                  (sqlite-query db "SELECT ?, typeof(?)" (list 2.0 2.0))
                  (list (vector 2.0 "real")))
    (assert-equal "#f binds as NULL"
                  (sqlite-query db "SELECT typeof(?)" (list #f))
                  (list (vector "null")))
    (assert-equal "SQL holding only a comment returns no rows"
                  (sqlite-query db "  -- nothing here" '())
                  '())
    (assert-raises "an unbindable value raises"
                   (lambda () (sqlite-query db "SELECT ?" (list 'sym))))
    (sqlite-close db)
    (let ((exn (assert-raises "a closed database refuses queries"
                              (lambda () (sqlite-query db "SELECT 1" '())))))
      (assert-true "the error says it is closed"
                   (and exn (string-contains (condition-text exn) "closed"))))
    (sqlite-close db)
    (assert-true "closing twice is harmless" #t))

  (display "\nTest 8: opening an impossible path raises SQLite's message\n")
  (let ((exn (assert-raises "open in a missing directory raises"
                            (lambda () (sqlite-open "/nonexistent-dir/x.db")))))
    (assert-true "the message is SQLite's, not a placeholder"
                 (and exn (string-contains (condition-text exn) "unable to open"))))

  (display "\nTest 9: /nix/store entries are read and ranked by version\n")
  (let ((h (make-string 32 #\a)))
    (define (version name)
      (guard (e (#t 'raised)) (sqlite-store-version (string-append h name))))
    (assert-equal "a store entry yields its version"
                  (version "-sqlite-3.53.3") "3.53.3")
    (assert-equal "an empty version is no entry, not an error"
                  (version "-sqlite-") #f)
    (assert-equal "a -dev output is no entry"
                  (version "-sqlite-3.53.3-dev") #f)
    (assert-equal "another package is no entry"
                  (version "-sqlitebrowser-3.12.2") #f))
  (assert-true "a higher minor is newer"
               (sqlite-version>? "3.53.3" "3.40.0"))
  (assert-true "a lower minor is not newer"
               (not (sqlite-version>? "3.40.0" "3.53.3")))
  (assert-true "fields compare as numbers, not text"
               (sqlite-version>? "3.10.0" "3.9.1"))
  (assert-true "an equal version is not newer"
               (not (sqlite-version>? "3.53.3" "3.53.3")))
  (assert-true "an extra field is newer"
               (sqlite-version>? "3.53.3.1" "3.53.3"))

  (test-exit))

(run-tests)
