;; http.ss
;; HTTP client library using libcurl through Chez's FFI.
;;
;; All request functions return (status-code . body-string).
;; Headers are alists: '(("Content-Type" . "application/json")).
;;
;; libcurl is loaded lazily on the first request, from the path in the
;; SCHEME_AGENT_LIBCURL environment variable when it is set. Otherwise the
;; bare soname libcurl.so.4 is tried, then each nix store directory named
;; in the first curl binary on PATH. Importing this library never needs
;; libcurl.

(library (scheme-agent http)
  (export http-get
          http-post
          http-put
          http-delete
          http-timeout
          http-connect-timeout
          http-poll-ms)
  (import (chezscheme))

  ;; libc gives us memcpy for the write callback. Wrapped in a define so it
  ;; stays a definition form inside the library body.
  (define load-libc (load-shared-object "libc.so.6"))
  (define c-memcpy (foreign-procedure "memcpy" (u8* uptr size_t) uptr))

  ;; --- libcurl constants -------------------------------------------------
  ;; The build reads no curl.h, so each value carries its derivation,
  ;; checked against the libcurl 8.23.0 header. CURLOPTTYPE_LONG = 0,
  ;; CURLOPTTYPE_OBJECTPOINT = STRINGPOINT = SLISTPOINT = 10000,
  ;; CURLOPTTYPE_FUNCTIONPOINT = 20000, CURLOPTTYPE_OFF_T = 30000.
  ;; OBJECTPOINT + 1
  (define CURLOPT_WRITEDATA 10001)
  ;; STRINGPOINT + 2
  (define CURLOPT_URL 10002)
  ;; FUNCTIONPOINT + 11
  (define CURLOPT_WRITEFUNCTION 20011)
  ;; LONG + 13
  (define CURLOPT_TIMEOUT 13)
  ;; SLISTPOINT + 23
  (define CURLOPT_HTTPHEADER 10023)
  ;; STRINGPOINT + 18
  (define CURLOPT_USERAGENT 10018)
  ;; STRINGPOINT + 36
  (define CURLOPT_CUSTOMREQUEST 10036)
  ;; STRINGPOINT + 65
  (define CURLOPT_CAINFO 10065)
  ;; LONG + 78
  (define CURLOPT_CONNECTTIMEOUT 78)
  ;; LONG + 99
  (define CURLOPT_NOSIGNAL 99)
  ;; OFF_T + 120
  (define CURLOPT_POSTFIELDSIZE_LARGE 30120)
  ;; OBJECTPOINT + 165
  (define CURLOPT_COPYPOSTFIELDS 10165)
  ;; CURLINFO_LONG (0x200000) + 2
  (define CURLINFO_RESPONSE_CODE #x200002)

  ;; Whole-request and connect timeouts in seconds, the values the curl
  ;; command line used (-m 600, --connect-timeout 10).
  (define http-timeout (make-parameter 600))
  (define http-connect-timeout (make-parameter 10))
  ;; Longest wait for the network, in milliseconds, before control is back
  ;; in Scheme, where Chez acts on a Ctrl-C.
  (define http-poll-ms (make-parameter 200))

  ;; --- Lazy libcurl binding ----------------------------------------------
  ;; foreign-procedure resolves its symbol when evaluated, so every libcurl
  ;; binding is created inside init-curl!, after the shared object loads.
  (define curl-ready #f)
  (define curl-easy-init #f)
  (define curl-easy-cleanup #f)
  (define curl-multi-init #f)
  (define curl-multi-cleanup #f)
  (define curl-multi-add-handle #f)
  (define curl-multi-remove-handle #f)
  (define curl-multi-perform #f)
  (define curl-multi-poll #f)
  (define curl-multi-info-read #f)
  (define curl-multi-strerror #f)
  (define curl-easy-strerror #f)
  (define curl-setopt-long #f)
  (define curl-setopt-ptr #f)
  (define curl-setopt-bytes #f)
  (define curl-setopt-off #f)
  (define curl-getinfo-bytes #f)
  (define curl-slist-append #f)
  (define curl-slist-free-all #f)

  ;; --- Finding libcurl ---------------------------------------------------
  ;; Under nix, libcurl.so.4 sits in its own store directory on no loader
  ;; path. The curl binary on PATH carries that directory in its RUNPATH,
  ;; so every /nix/store/<name> its bytes mention gives a candidate
  ;; <name>/lib/libcurl.so.4. Only candidates that exist are returned.

  (define store-prefix "/nix/store/")

  (define (prefix-at? s i prefix)
    (let ((end (+ i (string-length prefix))))
      (and (<= end (string-length s))
           (string=? (substring s i end) prefix))))

  ;; Store entries are cut at the first character that cannot be in a
  ;; store name: a slash, the RUNPATH colon, NUL, or any control byte.
  (define (store-name-end s i)
    (let loop ((j i))
      (if (and (< j (string-length s))
               (let ((c (string-ref s j)))
                 (and (char>? c #\space) (not (memv c '(#\/ #\:))))))
          (loop (+ j 1))
          j)))

  (define (store-libcurls s)
    (let ((len (string-length s)) (skip (string-length store-prefix)))
      (let loop ((i 0) (acc '()))
        (cond ((= i len) (reverse acc))
              ((prefix-at? s i store-prefix)
               (let* ((end (store-name-end s (+ i skip)))
                      (lib (string-append (substring s i end) "/lib/libcurl.so.4")))
                 (loop end (if (file-exists? lib) (cons lib acc) acc))))
              (else (loop (+ i 1) acc))))))

  (define (path-curl)
    (let ((path (or (getenv "PATH") "")))
      (let loop ((start 0) (i 0))
        (cond ((or (= i (string-length path)) (char=? (string-ref path i) #\:))
               ;; An empty entry gives /curl, not ./curl: harmless, never there.
               (let ((bin (string-append (substring path start i) "/curl")))
                 (cond ((file-exists? bin) bin)
                       ((= i (string-length path)) #f)
                       (else (loop (+ i 1) (+ i 1))))))
              (else (loop start (+ i 1)))))))

  ;; Latin-1 maps each byte to one character, so offsets stay byte offsets.
  (define (curl-libcurls)
    (let ((bin (path-curl)))
      (if bin
          (store-libcurls
           (call-with-port (open-file-input-port bin (file-options)
                                                 (buffer-mode block)
                                                 (make-transcoder (latin-1-codec)))
             get-string-all))
          '())))

  (define (try-load path)
    (guard (exn (#t #f))
      (load-shared-object path)
      #t))

  (define (load-libcurl!)
    (let ((hint (getenv "SCHEME_AGENT_LIBCURL")))
      (if (and hint (not (string=? hint "")))
          (unless (try-load hint)
            (error 'run-curl
                   (string-append "cannot load libcurl from " hint
                                  "; set SCHEME_AGENT_LIBCURL to the full path of libcurl.so.4")))
          (unless (or (try-load "libcurl.so.4") (exists try-load (curl-libcurls)))
            (error 'run-curl
                   (string-append "cannot load libcurl from libcurl.so.4 or the curl on PATH"
                                  "; set SCHEME_AGENT_LIBCURL to the full path of libcurl.so.4"))))))

  (define (init-curl!)
    (unless curl-ready
      (load-libcurl!)
      (set! curl-easy-init (foreign-procedure "curl_easy_init" () uptr))
      (set! curl-easy-cleanup (foreign-procedure "curl_easy_cleanup" (uptr) void))
      (set! curl-multi-init (foreign-procedure "curl_multi_init" () uptr))
      (set! curl-multi-cleanup (foreign-procedure "curl_multi_cleanup" (uptr) int))
      (set! curl-multi-add-handle
            (foreign-procedure "curl_multi_add_handle" (uptr uptr) int))
      (set! curl-multi-remove-handle
            (foreign-procedure "curl_multi_remove_handle" (uptr uptr) int))
      (set! curl-multi-perform (foreign-procedure "curl_multi_perform" (uptr u8*) int))
      (set! curl-multi-poll
            (foreign-procedure "curl_multi_poll" (uptr uptr unsigned int uptr) int))
      (set! curl-multi-info-read (foreign-procedure "curl_multi_info_read" (uptr u8*) uptr))
      (set! curl-multi-strerror (foreign-procedure "curl_multi_strerror" (int) string))
      (set! curl-easy-strerror (foreign-procedure "curl_easy_strerror" (int) string))
      ;; curl_easy_setopt and curl_easy_getinfo are C varargs functions:
      ;; one binding per argument type, each with (__varargs_after 2).
      (set! curl-setopt-long
            (foreign-procedure (__varargs_after 2) "curl_easy_setopt" (uptr int long) int))
      (set! curl-setopt-ptr
            (foreign-procedure (__varargs_after 2) "curl_easy_setopt" (uptr int uptr) int))
      (set! curl-setopt-bytes
            (foreign-procedure (__varargs_after 2) "curl_easy_setopt" (uptr int u8*) int))
      (set! curl-setopt-off
            (foreign-procedure (__varargs_after 2) "curl_easy_setopt" (uptr int integer-64) int))
      (set! curl-getinfo-bytes
            (foreign-procedure (__varargs_after 2) "curl_easy_getinfo" (uptr int u8*) int))
      (set! curl-slist-append (foreign-procedure "curl_slist_append" (uptr u8*) uptr))
      (set! curl-slist-free-all (foreign-procedure "curl_slist_free_all" (uptr) void))
      ;; No curl_global_init: curl_easy_init runs it on first use, and this
      ;; library makes no requests from more than one thread.
      (set! curl-ready #t)))

  ;; NUL-terminated UTF-8 bytes for a C string argument.
  (define (c-string s)
    (let* ((bv (string->utf8 s))
           (n (bytevector-length bv))
           (out (make-bytevector (+ n 1) 0)))
      (bytevector-copy! bv 0 out 0 n)
      out))

  ;; --- Write callback ----------------------------------------------------
  ;; One callable for the life of the library, locked so the collector never
  ;; moves code libcurl holds a pointer to. Each request registers its own
  ;; output port under an integer id passed as CURLOPT_WRITEDATA, so nothing
  ;; per-request is ever locked.
  (define sinks (make-eqv-hashtable))
  (define next-sink-id 0)

  (define write-callback
    (let ((code (foreign-callable
                 (lambda (ptr size nmemb id)
                   (let* ((n (* size nmemb))
                          (port (hashtable-ref sinks id #f)))
                     (if port
                         (let ((buf (make-bytevector n)))
                           (c-memcpy buf ptr n)
                           (put-bytevector port buf)
                           n)
                         0)))
                 (uptr size_t size_t uptr)
                 size_t)))
      (lock-object code)
      code))

  ;; Validate that the URL uses an allowed scheme (http:// or https://).
  ;; Raises an error for file://, gopher://, dict://, ftp://, etc.
  (define (validate-url-scheme url)
    (let* ((trimmed (let loop ((s url))
                      (if (and (> (string-length s) 0)
                               (char-whitespace? (string-ref s 0)))
                          (loop (substring s 1 (string-length s)))
                          s)))
           (lower (string-downcase trimmed)))
      (unless (or (and (>= (string-length lower) 7)
                       (string=? (substring lower 0 7) "http://"))
                  (and (>= (string-length lower) 8)
                       (string=? (substring lower 0 8) "https://")))
        (error 'run-curl
               "URL scheme not allowed; only http:// and https:// are permitted"
               url))))

  (define (check-code who rc)
    (unless (zero? rc)
      (error 'run-curl
             (string-append "curl error " (number->string rc) ": "
                            (curl-easy-strerror rc))
             who)))

  ;; The same for a CURLMcode, the result of a curl_multi call.
  (define (check-multi-code who rc)
    (unless (zero? rc)
      (error 'run-curl
             (string-append "curl multi error " (number->string rc) ": "
                            (curl-multi-strerror rc))
             who)))

  ;; Run the transfer on handle to its end; raise if it failed. This stands
  ;; in for curl_easy_perform, which returns only when the transfer ends.
  ;; Chez acts on Ctrl-C only while Scheme code runs, so under that call a
  ;; Ctrl-C waited for the reply. Here it is acted on between two polls.
  ;;
  ;; Interrupts are off inside curl_multi_perform because it calls
  ;; write-callback. With them on, a Ctrl-C handler could escape through
  ;; libcurl's own frames, and a collection could move the bytevector that
  ;; libcurl is about to write its count into.
  ;;
  ;; Turning them on again is also what makes Chez act on a Ctrl-C that
  ;; came during the poll. A loop of foreign calls alone does not: without
  ;; it, the Ctrl-C still waits for the reply.
  (define (perform-transfer url multi handle)
    (check-multi-code url (curl-multi-add-handle multi handle))
    (let ((count (make-bytevector 4)))
      (let loop ()
        (check-multi-code url (with-interrupts-disabled (curl-multi-perform multi count)))
        (unless (zero? (bytevector-s32-native-ref count 0))
          (check-multi-code url (curl-multi-poll multi 0 0 (http-poll-ms) 0))
          (loop)))
      ;; No transfer is running, so the one message is this transfer's
      ;; CURLMSG_DONE. struct CURLMsg is an int, a pointer at offset 8, and
      ;; at 16 a union that holds the CURLcode.
      (check-code url (foreign-ref 'int (curl-multi-info-read multi count) 16))))

  ;; Perform one request on a fresh easy handle; return (status . body).
  ;; The handles, header list and sink entry are released exactly once,
  ;; whatever happens. Not dynamic-wind: a guard with no matching clause
  ;; re-raises in the raiser's dynamic environment, which re-enters the
  ;; body and would run the exit thunk again, freeing twice.
  (define (run-curl method url headers body)
    (validate-url-scheme url)
    (init-curl!)
    (let ((handle (curl-easy-init))
          (multi 0)
          (slist 0)
          (id (begin (set! next-sink-id (+ next-sink-id 1)) next-sink-id)))
      (when (zero? handle)
        (error 'run-curl "curl_easy_init returned NULL" url))
      (let-values (((port extract) (open-bytevector-output-port)))
        (define (release!)
          (hashtable-delete! sinks id)
          ;; curl_slist_free_all accepts NULL, the list when no header was added.
          (curl-slist-free-all slist)
          ;; Both multi calls refuse NULL, the value when curl_multi_init was
          ;; not reached, and do nothing.
          (curl-multi-remove-handle multi handle)
          (curl-easy-cleanup handle)
          (curl-multi-cleanup multi))
        (hashtable-set! sinks id port)
        (let ((result
               (guard (e (#t (release!) (raise e)))
            (let ((setl (lambda (opt v) (check-code url (curl-setopt-long handle opt v))))
                  (sets (lambda (opt s) (check-code url (curl-setopt-bytes handle opt (c-string s))))))
              (sets CURLOPT_URL url)
              (sets CURLOPT_CUSTOMREQUEST method)
              (setl CURLOPT_CONNECTTIMEOUT (http-connect-timeout))
              (setl CURLOPT_TIMEOUT (http-timeout))
              (setl CURLOPT_NOSIGNAL 1)
              (sets CURLOPT_USERAGENT "scheme-agent")
              (let ((ca (or (getenv "SSL_CERT_FILE") (getenv "NIX_SSL_CERT_FILE"))))
                (when ca (sets CURLOPT_CAINFO ca)))
              (for-each
               (lambda (h)
                 (let ((next (curl-slist-append
                              slist (c-string (string-append (car h) ": " (cdr h))))))
                   (when (zero? next)
                     (error 'run-curl "curl_slist_append failed" (car h)))
                   (set! slist next)))
               headers)
              (unless (zero? slist)
                (check-code url (curl-setopt-ptr handle CURLOPT_HTTPHEADER slist)))
              (when body
                ;; Size first, then COPYPOSTFIELDS: libcurl keeps its own copy,
                ;; so no Scheme buffer outlives this call.
                (let ((bv (string->utf8 body)))
                  (check-code url (curl-setopt-off handle CURLOPT_POSTFIELDSIZE_LARGE
                                                   (bytevector-length bv)))
                  (check-code url (curl-setopt-bytes handle CURLOPT_COPYPOSTFIELDS bv))))
              (check-code url (curl-setopt-ptr handle CURLOPT_WRITEFUNCTION
                                               (foreign-callable-entry-point write-callback)))
              (check-code url (curl-setopt-ptr handle CURLOPT_WRITEDATA id))
              (set! multi (curl-multi-init))
              (when (zero? multi)
                (error 'run-curl "curl_multi_init returned NULL" url))
              (perform-transfer url multi handle)
              ;; CURLINFO_RESPONSE_CODE writes a C long (64-bit on x86_64).
              (let ((buf (make-bytevector 8 0)))
                (check-code url (curl-getinfo-bytes handle CURLINFO_RESPONSE_CODE buf))
                (cons (bytevector-s64-native-ref buf 0)
                      (utf8->string (extract))))))))
          (release!)
          result))))

  ;; --- Public API ---

  ;; GET request. Returns (status-code . body-string).
  (define (http-get url headers)
    (run-curl "GET" url headers #f))

  ;; POST request with body string. Returns (status-code . body-string).
  (define (http-post url headers body)
    (run-curl "POST" url headers body))

  ;; PUT request with body string. Returns (status-code . body-string).
  (define (http-put url headers body)
    (run-curl "PUT" url headers body))

  ;; DELETE request. Returns (status-code . body-string).
  (define (http-delete url headers)
    (run-curl "DELETE" url headers #f))

  )
