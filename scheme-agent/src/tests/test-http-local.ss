;; test-http-local.ss
;; Tests for (scheme-agent http) against a local echo server.
;; Needs python3 and a curl on PATH (libcurl is found through it under nix).
;; No Ollama needed.

(import (chezscheme)
        (scheme-agent http))

(define pass-count 0)
(define fail-count 0)

(define (assert-true desc val)
  (if val
      (begin (set! pass-count (+ pass-count 1))
             (display "  PASS: ") (display desc) (newline))
      (begin (set! fail-count (+ fail-count 1))
             (display "  FAIL: ") (display desc) (newline))))

(define (string-contains haystack needle)
  (let ((hl (string-length haystack)) (nl (string-length needle)))
    (let loop ((i 0))
      (cond ((> (+ i nl) hl) #f)
            ((string=? (substring haystack i (+ i nl)) needle) #t)
            (else (loop (+ i 1)))))))

;; Run thunk; return the raised condition's message (with irritants), or #f.
(define (error-text thunk)
  (guard (exn (#t (call-with-string-output-port
                   (lambda (p)
                     (when (message-condition? exn)
                       (display (condition-message exn) p))
                     (when (irritants-condition? exn)
                       (display " " p)
                       (display (condition-irritants exn) p))))))
    (thunk)
    #f))

;; Start the echo server; return its base URL.
(define server-script
  (let ((dir (path-parent (car (command-line)))))
    (string-append (if (string=? dir "") "." dir) "/echo-server.py")))

(define tests-dir
  (let ((dir (path-parent (car (command-line)))))
    (if (string=? dir "") "." dir)))

;; Run http-child.ss on url in a fresh process, with env (a shell
;; assignment prefix) set. Returns its first output line.
(define (child-output env url)
  (let-values (((to-stdin from-stdout from-stderr pid)
                (open-process-ports
                 (string-append env " exec scheme --libdirs " tests-dir "/.. --program "
                                tests-dir "/http-child.ss '" url "' 2>&1")
                 (buffer-mode line)
                 (make-transcoder (utf-8-codec)))))
    (close-port to-stdin)
    (let ((line (get-line from-stdout)))
      (close-port from-stdout)
      (close-port from-stderr)
      (if (eof-object? line) "" line))))

;; Start http-child.ss on url, wait until the server has the request, send
;; the child SIGINT, and return the seconds from the signal to its exit.
;; seen-url answers only once the server is holding a request.
(define (interrupted-child-seconds url seen-url)
  (let-values (((to-stdin from-stdout from-stderr pid)
                (open-process-ports
                 (string-append "exec scheme --libdirs " tests-dir "/.. --program "
                                tests-dir "/http-child.ss '" url "' 2>&1")
                 (buffer-mode line)
                 (make-transcoder (utf-8-codec)))))
    (close-port to-stdin)
    (http-get seen-url '())
    (let ((t0 (current-time 'time-monotonic)))
      (system (string-append "kill -INT " (number->string pid)))
      ;; The pipe reaches its end when the child is gone.
      (get-string-all from-stdout)
      (close-port from-stdout)
      (close-port from-stderr)
      (let ((d (time-difference (current-time 'time-monotonic) t0)))
        (+ (time-second d) (/ (time-nanosecond d) 1e9))))))

;; First output line of a shell command.
(define (shell-line cmd)
  (let-values (((to-stdin from-stdout from-stderr pid)
                (open-process-ports cmd (buffer-mode line) (make-transcoder (utf-8-codec)))))
    (close-port to-stdin)
    (let ((line (get-line from-stdout)))
      (close-port from-stdout)
      (close-port from-stderr)
      line)))

;; Directory of the libcurl this process loaded, read from /proc/self/maps,
;; so the lookup tests do not depend on the code they test.
(define (loaded-libcurl-dir)
  (let ((maps (call-with-input-file "/proc/self/maps" get-string-all)))
    (let loop ((lines (let split ((i 0) (start 0) (acc '()))
                        (cond ((= i (string-length maps))
                               (reverse (cons (substring maps start i) acc)))
                              ((char=? (string-ref maps i) #\newline)
                               (split (+ i 1) (+ i 1) (cons (substring maps start i) acc)))
                              (else (split (+ i 1) start acc))))))
      (cond ((null? lines) #f)
            ((string-contains (car lines) "/libcurl.so")
             (let* ((line (car lines))
                    (slash (let find ((i 0))
                             (if (char=? (string-ref line i) #\/) i (find (+ i 1)))))
                    (path (substring line slash (string-length line))))
               (path-parent path)))
            (else (loop (cdr lines)))))))

;; A directory holding a fake `curl` whose bytes are the given strings,
;; each followed by NUL, the way an ELF stores its RUNPATH.
;; A string that is a bytevector is written without the NUL.
(define (fake-curl-dir . strings)
  (let ((dir (shell-line "mktemp -d")))
    (call-with-port (open-file-output-port (string-append dir "/curl"))
      (lambda (p)
        (for-each (lambda (s)
                    (if (bytevector? s)
                        (put-bytevector p s)
                        (begin (put-bytevector p (string->utf8 s)) (put-u8 p 0))))
                  strings)))
    dir))

;; Environment prefix for a child with no SCHEME_AGENT_LIBCURL, no loader
;; path, and path-head in front of PATH.
(define (path-env path-head)
  (string-append "unset SCHEME_AGENT_LIBCURL; LD_LIBRARY_PATH=/nonexistent PATH=" path-head "$PATH"))
(define (no-hint-env dir) (path-env (string-append dir ":")))

;; Resident set size of this process in pages.
(define (rss-pages)
  (let* ((statm (call-with-input-file "/proc/self/statm" get-line))
         (sp (let find ((i 0)) (if (char=? (string-ref statm i) #\space) i (find (+ i 1)))))
         (rest (substring statm (+ sp 1) (string-length statm)))
         (sp2 (let find ((i 0)) (if (char=? (string-ref rest i) #\space) i (find (+ i 1))))))
    (string->number (substring rest 0 sp2))))

(define hole-url #f)

(define (start-server)
  (let-values (((to-stdin from-stdout from-stderr pid)
                (open-process-ports (string-append "exec python3 " server-script)
                                    (buffer-mode line)
                                    (make-transcoder (utf-8-codec)))))
    (close-port to-stdin)
    (let* ((port-line (get-line from-stdout))
           (hole-line (get-line from-stdout)))
      (set! hole-url (string-append "http://127.0.0.1:" hole-line "/"))
      (string-append "http://127.0.0.1:" port-line))))

(define (run-tests base)
  (display "=== scheme-agent HTTP client, local server ===\n\n")

  (display "Test: large POST body round-trips\n")
  (let* ((body (make-string 300000 #\a))
         (resp (guard (exn (#t (cons 'error exn)))
                 (http-post (string-append base "/echo")
                            '(("Content-Type" . "application/octet-stream"))
                            body))))
    (assert-true "status is 201" (equal? (car resp) 201))
    (assert-true "300,000-byte body echoed byte-for-byte"
                 (and (string? (cdr resp)) (string=? (cdr resp) body))))

  (display "\nTest: refused connection raises a CURLcode error\n")
  (let ((msg (error-text (lambda () (http-get "http://127.0.0.1:1/" '())))))
    (assert-true "raises" (string? msg))
    (assert-true "message names curl error 7"
                 (and (string? msg) (string-contains msg "curl error 7"))))

  (display "\nTest: request header and status survive the round trip\n")
  (let ((resp (http-get (string-append base "/header") '(("X-Test" . "hello-echo")))))
    (assert-true "status is 201" (equal? (car resp) 201))
    (assert-true "X-Test header echoed" (equal? (cdr resp) "hello-echo")))

  (display "\nTest: PUT and DELETE send their method\n")
  (assert-true "PUT" (equal? (cdr (http-put (string-append base "/method") '() "x")) "PUT"))
  (assert-true "DELETE" (equal? (cdr (http-delete (string-append base "/method") '())) "DELETE"))

  (display "\nTest: non-ASCII body round-trips\n")
  (let* ((body "\x4e2d;\x6587; caf\xe9; \x1f600;")
         (resp (http-post (string-append base "/echo")
                          '(("Content-Type" . "text/plain; charset=utf-8"))
                          body)))
    (assert-true "UTF-8 body unchanged" (equal? (cdr resp) body)))

  (display "\nTest: a failed request under a non-matching guard frees once\n")
  ;; A guard with no matching clause re-raises in the original dynamic
  ;; environment, re-entering the request. A second curl_slist_free_all or
  ;; curl_easy_cleanup there aborts the process (free(): invalid pointer).
  (assert-true "nested guard survives a refused request with headers"
               (let loop ((i 0))
                 (or (= i 20)
                     (and (eq? 'caught
                               (guard (e (#t 'caught))
                                 (guard (e ((string? e) 'wrong))
                                   (http-get "http://127.0.0.1:1/"
                                             '(("X-A" . "1") ("X-B" . "2"))))))
                          (loop (+ i 1))))))
  (assert-true "and the next request still works"
               (equal? (cdr (http-get (string-append base "/method") '())) "GET"))

  (display "\nTest: a request that fails before its transfer starts is released\n")
  ;; Chez reports a bad pointer given to libcurl as an exception as well, so
  ;; the message must be the header's own.
  (let ((msg (error-text (lambda ()
                           (http-get (string-append base "/method")
                                     '(("X-A" . "1") ("X-B" . 2)))))))
    (assert-true (string-append "a header value that is not a string raises (" (or msg "") ")")
                 (and msg (string-contains msg "is not a string"))))
  (assert-true "and the next request still works"
               (equal? (cdr (http-get (string-append base "/method") '())) "GET"))

  (display "\nTest: the header list is freed after each request\n")
  ;; 400 requests with 16 headers of 4 KiB leak about 26 MB if
  ;; curl_slist_free_all is skipped.
  (let ((headers (map (lambda (i) (cons (string-append "X-Pad-" (number->string i))
                                        (make-string 4096 #\p)))
                      (iota 16)))
        (url (string-append base "/method")))
    (http-get url headers)
    (collect (collect-maximum-generation))
    (let ((before (rss-pages)))
      (do ((i 0 (+ i 1))) ((= i 400)) (http-get url headers))
      (collect (collect-maximum-generation))
      (let ((grown-kb (* 4 (- (rss-pages) before))))
        (assert-true (string-append "RSS grew under 12 MB (" (number->string grown-kb) " KB)")
                     (< grown-kb 12288)))))

  (display "\nTest: requests carry a User-Agent\n")
  (assert-true "User-Agent is scheme-agent"
               (equal? (cdr (http-get (string-append base "/ua") '())) "scheme-agent"))

  (display "\nTest: a missing libcurl names SCHEME_AGENT_LIBCURL\n")
  (let ((out (child-output "SCHEME_AGENT_LIBCURL=/nonexistent/libcurl.so.4"
                           "http://127.0.0.1:1/")))
    (assert-true "error names the bad path"
                 (string-contains out "cannot load libcurl from /nonexistent/libcurl.so.4"))
    (assert-true "error names SCHEME_AGENT_LIBCURL"
                 (string-contains out "set SCHEME_AGENT_LIBCURL")))
  (assert-true "an empty SCHEME_AGENT_LIBCURL counts as unset"
               (string=? (child-output "SCHEME_AGENT_LIBCURL= LD_LIBRARY_PATH=/nonexistent"
                                       (string-append base "/method"))
                         "OK 201"))

  (display "\nTest: without SCHEME_AGENT_LIBCURL, libcurl comes from the curl on PATH\n")
  ;; Under nix, libcurl.so.4 is on no loader path; the curl binary's
  ;; RUNPATH names its store directory. LD_LIBRARY_PATH=/nonexistent keeps
  ;; the bare soname from resolving, so only that lookup can succeed.
  (let ((real (loaded-libcurl-dir)))
    (assert-true "this process loaded a nix libcurl"
                 (and real (string-contains real "-curl-")))
    (assert-true "the real curl on PATH is enough (main.ss, README, bench)"
                 (string=? (child-output "unset SCHEME_AGENT_LIBCURL; LD_LIBRARY_PATH=/nonexistent"
                                         (string-append base "/method"))
                           "OK 201"))
    (assert-true "a store directory without the library is skipped for the next one"
                 (string=? (child-output (no-hint-env (fake-curl-dir "/nix/store/zzz999-curl-8.0.0/lib" real))
                                         (string-append base "/method"))
                           "OK 201"))
    (let ((out (child-output (no-hint-env (fake-curl-dir "/nix/store/zzz999-curl-8.0.0/lib"))
                             (string-append base "/method"))))
      (assert-true "only the first curl on PATH is read"
                   (string-contains out "cannot load libcurl"))
      (assert-true "the error names both places it looked"
                   (string-contains out "cannot load libcurl from libcurl.so.4 or the curl on PATH"))
      (assert-true "and names SCHEME_AGENT_LIBCURL"
                   (string-contains out "set SCHEME_AGENT_LIBCURL")))
    (assert-true "a curl with no store path gives the same error"
                 (string-contains (child-output (no-hint-env (fake-curl-dir "/usr/lib"))
                                                (string-append base "/method"))
                                  "cannot load libcurl from libcurl.so.4 or the curl on PATH"))
    (let ((entry (path-parent real)))
      (assert-true "a store path at the first byte of the file is found"
                   (string=? (child-output (no-hint-env (fake-curl-dir entry))
                                           (string-append base "/method"))
                             "OK 201"))
      (assert-true "a store name may end the file"
                   (string=? (child-output (no-hint-env (fake-curl-dir "x" (string->utf8 entry)))
                                           (string-append base "/method"))
                             "OK 201"))
      (assert-true "a space ends a store name"
                   (string=? (child-output (no-hint-env (fake-curl-dir (string-append entry " tail")))
                                           (string-append base "/method"))
                             "OK 201"))
      (assert-true "a one-letter store name does not swallow the path after it"
                   (string=? (child-output (no-hint-env (fake-curl-dir "/nix/store/a"
                                                                       (string-append "x" real)))
                                           (string-append base "/method"))
                             "OK 201")))
    (let ((decoy (fake-curl-dir "/nix/store/zzz999-curl-8.0.0/lib")))
      (assert-true "an empty PATH entry does not hide the entries after it"
                   (string-contains (child-output (path-env (string-append ":" decoy ":"))
                                                  (string-append base "/method"))
                                    "cannot load libcurl"))
      (assert-true "nor does an empty entry in the middle"
                   (string-contains (child-output (path-env (string-append "/nonexistent::" decoy ":"))
                                                  (string-append base "/method"))
                                    "cannot load libcurl")))
    (assert-true "RUNPATH entries joined by colons are each tried"
                 (string=? (child-output (no-hint-env
                                          (fake-curl-dir (string-append "/nix/store/aaa111-zlib-1.3/lib:" real)))
                                         (string-append base "/method"))
                           "OK 201")))

  (display "\nTest: CA bundle comes from SSL_CERT_FILE or NIX_SSL_CERT_FILE\n")
  ;; A missing CA file fails as CURLcode 77 before any TLS byte is sent.
  ;; Without CAINFO the handshake with the plain-HTTP server fails as 35.
  (let ((https (string-append "https" (substring base 4 (string-length base)) "/method")))
    (assert-true "SSL_CERT_FILE alone is used"
                 (string-contains
                  (child-output "unset NIX_SSL_CERT_FILE; SSL_CERT_FILE=/nonexistent/ca.pem" https)
                  "curl error 77"))
    (assert-true "NIX_SSL_CERT_FILE alone is used"
                 (string-contains
                  (child-output "unset SSL_CERT_FILE; NIX_SSL_CERT_FILE=/nonexistent/ca.pem" https)
                  "curl error 77")))

  (display "\nTest: timeouts\n")
  (assert-true "default whole-request timeout is 600 s" (eqv? (http-timeout) 600))
  (assert-true "default connect timeout is 10 s" (eqv? (http-connect-timeout) 10))
  (assert-true "default wait between looks for a Ctrl-C is 200 ms" (eqv? (http-poll-ms) 200))
  (let ((msg (error-text (lambda ()
                           (parameterize ((http-timeout 1))
                             (http-get (string-append base "/slow") '()))))))
    (assert-true "a 1 s timeout cuts off a 3 s reply with curl error 28"
                 (and (string? msg) (string-contains msg "curl error 28"))))
  (let* ((t0 (current-time))
         (msg (error-text (lambda ()
                            (parameterize ((http-connect-timeout 1) (http-timeout 8))
                              (http-get hole-url '())))))
         (secs (time-second (time-difference (current-time) t0))))
    (assert-true "a 1 s connect timeout gives up on a full listen queue"
                 (and (string? msg) (string-contains msg "curl error 28")))
    (assert-true "and within 4 s, before the 8 s whole-request timeout"
                 (< secs 4)))

  (display "\nTest: Ctrl-C ends a request in flight\n")
  ;; /held answers after 8 s, as a model does that is still generating.
  (let ((secs (interrupted-child-seconds (string-append base "/held")
                                         (string-append base "/held-seen"))))
    (assert-true (string-append "the process ends within 3 s of SIGINT ("
                                (number->string secs) " s)")
                 (< secs 3)))

  (display "\nTest: a request that a Ctrl-C handler leaves by raising is released\n")
  ;; The timer stands in for Ctrl-C: Chez runs both handlers at the same
  ;; points, and the timer picks the point by a count of procedure calls.
  ;; Some of these counts end while a reply is arriving. A handler run there,
  ;; inside libcurl's call to write-callback, makes curl_multi_cleanup refuse
  ;; the handle, and its sockets stay open.
  (let ((url (string-append base "/echo"))
        (body (make-string 300000 #\a))
        (open-fds (lambda () (length (directory-list "/proc/self/fd"))))
        (saved (timer-interrupt-handler)))
    (http-post url '() body)
    (timer-interrupt-handler (lambda () (raise 'stop)))
    (let* ((before (open-fds))
           (stopped
            (let loop ((i 1) (stopped 0))
              (if (> i 60)
                  stopped
                  (let ((r (guard (e ((eq? e 'stop) 'stop))
                             (set-timer (* 25 i))
                             (http-post url '() body))))
                    (set-timer 0)
                    (loop (+ i 1) (if (eq? r 'stop) (+ stopped 1) stopped))))))
           (left (- (open-fds) before)))
      (timer-interrupt-handler saved)
      (assert-true (string-append "the handler ended all 60 requests ("
                                  (number->string stopped) ")")
                   (= stopped 60))
      (assert-true (string-append "none left a descriptor open ("
                                  (number->string left) ")")
                   (= left 0))
      (assert-true "and the next request still works"
                   (equal? (cdr (http-post url '() body)) body))))

  (display "\nTest: scheme validation still runs first\n")
  (let ((msg (error-text (lambda () (http-get "file:///etc/passwd" '())))))
    (assert-true "file:// rejected" (and (string? msg) (string-contains msg "URL scheme")))))

(let ((base (start-server)))
  (dynamic-wind
    (lambda () #f)
    (lambda () (run-tests base))
    (lambda ()
      (guard (exn (#t #f)) (http-get (string-append base "/shutdown") '())))))

(newline)
(display pass-count) (display " passed, ")
(display fail-count) (display " failed\n")
(exit (if (zero? fail-count) 0 1))
