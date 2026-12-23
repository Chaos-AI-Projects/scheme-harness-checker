;; safety.ss
;; Safety gate: validates Scheme code via harness-checker before eval.
;;
;; Writes code to a temp file, spawns harness-checker as a subprocess,
;; and returns (ok) or (violations . "output-text").

(library (scheme-agent safety)
  (export make-safety-config
          safety-config?
          default-safety-config
          validate-scheme-code)
  (import (chezscheme)
          (scheme-agent util))

  ;; Load libc for waitpid (same pattern as http.ss).
  (define load-libc (load-shared-object "libc.so.6"))
  (define c-waitpid (foreign-procedure "waitpid" (int uptr int) int))

  (define c-getpid (foreign-procedure "getpid" () int))

  (define (process-wait pid)
    (let ((status-buf (foreign-alloc 4)))
      (c-waitpid pid status-buf 0)
      (let ((raw-status (foreign-ref 'int status-buf 0)))
        (foreign-free status-buf)
        (bitwise-arithmetic-shift-right (bitwise-and raw-status #xFF00) 8))))

  ;; Monotonic counter for unique temp file names.
  (define eval-counter 0)

  ;; Safety configuration record.
  (define-record-type safety-config
    (fields checker-libdirs   ;; --libdirs for harness-checker
            checker-program   ;; path to harness-checker main.ss
            whitelist-path    ;; path to whitelist file
            signatures-path   ;; path to type-signatures.scm (or #f)
            termination-depth ;; integer or #f
            ))

  ;; The harness-checker root holds this library at scheme-agent/src. It is
  ;; found from the library directory this library came from, never from the
  ;; working directory, where another project may have its own src/main.ss.
  (define (checker-root)
    (let ((home (find (lambda (dir)
                        (file-exists? (string-append (car dir) "/scheme-agent/safety.ss")))
                      (library-directories))))
      (unless home
        (error 'default-safety-config "cannot find the harness-checker root"))
      (string-append (car home) "/../..")))

  ;; The checker needs packrat-extended too, so it gets the library
  ;; directories this process was started with.
  (define (default-safety-config)
    (let ((root (checker-root)))
      (make-safety-config
       (fold-left (lambda (acc dir) (string-append acc ":" (car dir)))
                  (string-append root "/src")
                  (library-directories))
       (string-append root "/src/main.ss")
       (string-append root "/data/minimal-safe.txt")
       (string-append root "/data/type-signatures.scm")
       20)))  ;; termination depth limit for LLM-generated code

  ;; What the checker prints when it accepts a program.
  (define checker-ok "OK: No violations found.\n")

  ;; Generate a unique temp file path.
  (define (make-temp-path)
    (set! eval-counter (+ eval-counter 1))
    (format "/tmp/scheme-eval-~a-~a.ss" (c-getpid) eval-counter))

  ;; shell-quote imported from (scheme-agent util)

  ;; Validate Scheme code by running harness-checker as a subprocess.
  ;; Returns (ok) if code passes all checks, or (violations . "output")
  ;; if any violations are found.
  (define validate-scheme-code
    (case-lambda
      ((code) (validate-scheme-code code (default-safety-config)))
      ((code config)
       (let ((temp-path (make-temp-path)))
         (dynamic-wind
           (lambda ()
             ;; Write code to temp file
             (let ((port (open-output-file temp-path)))
               (display code port)
               (close-port port)))
           (lambda ()
             ;; Build and run harness-checker command
             (let* ((depth (safety-config-termination-depth config))
                    (sigs (safety-config-signatures-path config))
                    (cmd (string-append
                          "scheme --libdirs "
                          (shell-quote (safety-config-checker-libdirs config))
                          " --program "
                          (shell-quote (safety-config-checker-program config))
                          (if depth
                              (string-append " --termination-depth "
                                             (number->string depth))
                              "")
                          " " (shell-quote temp-path)
                          " " (shell-quote (safety-config-whitelist-path config))
                          (if sigs
                              (string-append " " (shell-quote sigs))
                              ""))))
               (let-values (((to-stdin from-stdout from-stderr pid)
                             (open-process-ports cmd
                                                 (buffer-mode block)
                                                 (make-transcoder (utf-8-codec)))))
                 (close-port to-stdin)
                 (let* ((stdout-output (read-all-string from-stdout))
                        (stderr-output (read-all-string from-stderr)))
                   (close-port from-stdout)
                   (close-port from-stderr)
                   (let ((exit-code (process-wait pid)))
                     ;; A checker killed by a signal reads as exit code 0, so
                     ;; the code alone is not enough.
                     (if (and (zero? exit-code) (string=? stdout-output checker-ok))
                         '(ok)
                         (cons 'violations
                               (string-append stdout-output stderr-output))))))))
           (lambda ()
             ;; Cleanup: always delete temp file
             (when (file-exists? temp-path)
               (delete-file temp-path))))))))

  )
