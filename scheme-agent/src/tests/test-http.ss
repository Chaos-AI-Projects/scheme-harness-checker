;; test-http.ss
;; Tests for (scheme-agent http) — hits Ollama at http://127.0.0.1:11434.
;;
;; Usage:
;;   scheme --libdirs ../src:<packrat-ext-path>:<packrat-examples-path> --program test-http.ss
;;
;; Requires a running Ollama instance.

(import (rnrs)
        (scheme-agent http)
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

(define (run-tests)
  (display "=== scheme-agent HTTP client tests ===\n\n")

  ;; --- URL scheme validation tests (no Ollama needed) ---
  (display "URL scheme validation tests\n")

  ;; file:// via http-get must be rejected
  (display "\nTest: http-get rejects file:// URL\n")
  (let ((raised #f)
        (msg ""))
    (guard (exn
            (#t (set! raised #t)
                (when (message-condition? exn)
                  (set! msg (condition-message exn)))))
      (http-get "file:///etc/passwd" '()))
    (assert-true "http-get raises on file:// URL" raised)
    (assert-true "error mentions URL scheme"
                 (string-contains msg "URL scheme")))

  ;; file:// via http-post must be rejected
  (display "\nTest: http-post rejects file:// URL\n")
  (let ((raised #f)
        (msg ""))
    (guard (exn
            (#t (set! raised #t)
                (when (message-condition? exn)
                  (set! msg (condition-message exn)))))
      (http-post "file:///etc/passwd" '() "body"))
    (assert-true "http-post raises on file:// URL" raised)
    (assert-true "error mentions URL scheme"
                 (string-contains msg "URL scheme")))

  ;; gopher:// must be rejected
  (display "\nTest: http-get rejects gopher:// URL\n")
  (let ((raised #f)
        (msg ""))
    (guard (exn
            (#t (set! raised #t)
                (when (message-condition? exn)
                  (set! msg (condition-message exn)))))
      (http-get "gopher://example.com" '()))
    (assert-true "http-get raises on gopher:// URL" raised)
    (assert-true "error mentions URL scheme"
                 (string-contains msg "URL scheme")))

  ;; dict:// must be rejected
  (display "\nTest: http-get rejects dict:// URL\n")
  (let ((raised #f)
        (msg ""))
    (guard (exn
            (#t (set! raised #t)
                (when (message-condition? exn)
                  (set! msg (condition-message exn)))))
      (http-get "dict://example.com" '()))
    (assert-true "http-get raises on dict:// URL" raised)
    (assert-true "error mentions URL scheme"
                 (string-contains msg "URL scheme")))

  ;; ftp:// must be rejected
  (display "\nTest: http-get rejects ftp:// URL\n")
  (let ((raised #f)
        (msg ""))
    (guard (exn
            (#t (set! raised #t)
                (when (message-condition? exn)
                  (set! msg (condition-message exn)))))
      (http-get "ftp://example.com" '()))
    (assert-true "http-get raises on ftp:// URL" raised)
    (assert-true "error mentions URL scheme"
                 (string-contains msg "URL scheme")))

  ;; FILE:// (case-insensitive) must be rejected
  (display "\nTest: http-get rejects FILE:// URL (case-insensitive)\n")
  (let ((raised #f)
        (msg ""))
    (guard (exn
            (#t (set! raised #t)
                (when (message-condition? exn)
                  (set! msg (condition-message exn)))))
      (http-get "FILE:///etc/passwd" '()))
    (assert-true "http-get raises on FILE:// URL (case-insensitive)" raised)
    (assert-true "error mentions URL scheme"
                 (string-contains msg "URL scheme")))

  ;; http:// and https:// pass validation (tested by Ollama tests below)

  ;; --- Ollama-dependent tests ---

  ;; Test 1: GET /api/tags from Ollama
  (display "Test 1: GET http://127.0.0.1:11434/api/tags\n")
  (guard (exn
          (#t (set! fail-count (+ fail-count 1))
              (display "  FAIL: exception raised: ")
              (display (condition-message exn))
              (newline)))
    (let* ((result (http-get "http://127.0.0.1:11434/api/tags" '()))
           (status (car result))
           (body (cdr result)))
      (assert-equal "status code is 200" status 200)
      (assert-true "body is non-empty" (> (string-length body) 0))
      ;; Parse JSON
      (let ((parsed (json-read (open-string-input-port body))))
        (assert-true "JSON parses successfully" #t)
        (assert-true "parsed result is a vector (JSON object)"
                     (vector? parsed)))))

  ;; Test 2: POST to a non-existent endpoint (expect non-200 or connection error handled)
  (display "\nTest 2: POST to Ollama /api/chat with empty body\n")
  (guard (exn
          (#t (set! fail-count (+ fail-count 1))
              (display "  FAIL: exception raised: ")
              (display (condition-message exn))
              (newline)))
    (let* ((body (call-with-string-output-port
                  (lambda (p) (json-write '() p))))
           (result (http-post "http://127.0.0.1:11434/api/chat"
                              '(("Content-Type" . "application/json"))
                              body))
           (status (car result)))
      (assert-true "status code is a number" (number? status))
      (assert-true "got an HTTP response" (> status 0))))

  ;; Test 3: GET Ollama root endpoint
  (display "\nTest 3: GET http://127.0.0.1:11434/\n")
  (guard (exn
          (#t (set! fail-count (+ fail-count 1))
              (display "  FAIL: exception raised: ")
              (display (condition-message exn))
              (newline)))
    (let* ((result (http-get "http://127.0.0.1:11434/" '()))
           (status (car result))
           (body (cdr result)))
      (assert-equal "status code is 200" status 200)
      (assert-true "body contains 'Ollama'" (string-contains body "Ollama"))))

  ;; Summary
  (newline)
  (display "=== Results: ")
  (display pass-count)
  (display " passed, ")
  (display fail-count)
  (display " failed ===\n")
  (when (> fail-count 0)
    (exit 1)))

;; Helper: check if a string contains a substring
(define (string-contains haystack needle)
  (let ((hlen (string-length haystack))
        (nlen (string-length needle)))
    (let loop ((i 0))
      (cond
        ((> (+ i nlen) hlen) #f)
        ((string=? (substring haystack i (+ i nlen)) needle) #t)
        (else (loop (+ i 1)))))))

(run-tests)
