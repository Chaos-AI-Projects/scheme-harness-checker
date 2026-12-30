;; scheme-eval.ss
;; Safety-gated Scheme code execution tool for scheme-agent.
;;
;; Validates LLM-generated code via harness-checker, then evaluates
;; approved code in a sandboxed environment with timeout protection.

(library (scheme-agent tools scheme-eval)
  (export scheme-eval-tool make-sandbox-env sandbox-evaluate names-to-load)
  (import (chezscheme)
          (scheme-agent tool-registry)
          (scheme-agent safety)
          (scheme-agent llm-client)
          (scheme-agent procedures)
          (chaos json))

  ;; -----------------------------------------------------------------------
  ;; Sandbox environment
  ;; -----------------------------------------------------------------------

  ;; Where needle starts in haystack, or #f.
  (define (string-contains haystack needle)
    (let ((hlen (string-length haystack))
          (nlen (string-length needle)))
      (let loop ((i 0))
        (cond
          ((> (+ i nlen) hlen) #f)
          ((string=? (substring haystack i (+ i nlen)) needle) i)
          (else (loop (+ i 1)))))))

  ;; Build a restricted environment with only whitelisted bindings.
  ;; Base: (rnrs) provides R6RS standard bindings (no eval/environment).
  ;; Then add Chez-specific whitelisted identifiers.
  ;; Extra whitelisted identifiers not in (rnrs) that we provide.
  ;; Each entry: (symbol . value).
  (define sandbox-extras
    (list
     ;; R5RS arithmetic (not in R6RS)
     (cons 'quotient quotient)
     (cons 'remainder remainder)
     (cons 'modulo modulo)
     ;; Chez-specific
     (cons 'format format)
     ;; string-contains: whitelisted but not a Chez built-in
     (cons 'string-contains string-contains)))

  ;; tools is an alist of (symbol . procedure) bound beside the extras,
  ;; such as the bridged AgentDojo tools of harness-checker/paper_eval.
  (define make-sandbox-env
    (case-lambda
      (() (make-sandbox-env '()))
      ((tools)
       (let ((env (copy-environment
                   (environment '(rnrs) '(rnrs mutable-pairs))
                   #t)))  ;; #t = mutable copy
         ;; Add extra whitelisted procedures
         (for-each (lambda (pair)
                     (define-top-level-value (car pair) (cdr pair) env))
                   (append sandbox-extras tools))
         env))))

  ;; -----------------------------------------------------------------------
  ;; Multi-expression eval with output capture and timeout
  ;; -----------------------------------------------------------------------

  ;; Default tick budget for the engine (computation steps).
  (define default-tick-budget 10000000)

  ;; Evaluate all expressions in code-string sequentially in env.
  ;; Returns the value of the last expression.
  (define (eval-all code-string env)
    (let ((port (open-string-input-port code-string)))
      (let loop ((result (void)))
        (let ((expr (read port)))
          (if (eof-object? expr)
              result
              (loop (eval expr env)))))))

  ;; Evaluate code-string in env with a tick-based timeout.
  ;; Returns the result or raises an error on timeout.
  (define (eval-with-timeout code-string env ticks)
    (let ((eng (make-engine (lambda () (eval-all code-string env)))))
      (eng ticks
           (lambda (remaining-ticks value) value)
           (lambda (new-engine)
             (error 'scheme-eval "execution timed out")))))

  ;; About the most characters of a value that sandbox-evaluate writes.
  (define value-text-limit 1000)

  ;; The same for a result that execute_scheme_code shows.
  (define result-text-limit 100000)

  (define (->text value) (call-with-string-output-port (lambda (p) (write value p))))

  ;; What is left of room, a count of characters, once value is written;
  ;; below 0 when it does not fit. It stops there, before the write, because
  ;; a small value whose parts are shared can be endless to write out.
  (define (room-after value room)
    (cond ((< room (least-length value)) -1)
          ((pair? value) (room-after (cdr value) (room-after (car value) (- room 1))))
          ((vector? value) (room-after (vector->list value) (- room 1)))
          (else (- room (string-length (->text value))))))

  ;; No more than the characters it takes to write value, found without
  ;; writing it: a huge number takes minutes to write. A digit holds under
  ;; 4 bits.
  (define (least-length value)
    (cond ((string? value) (string-length value))
          ((symbol? value) (string-length (symbol->string value)))
          ((vector? value) (vector-length value))
          ((and (number? value) (exact? value))
           (let ((parts (list (real-part value) (imag-part value))))
             (quotient (apply max (map bitwise-length (append (map numerator parts) (map denominator parts))))
                       4)))
          (else 0)))

  ;; The value of code's last expression as data in text, or #f when it has
  ;; none, is a procedure, raises, runs out of time or is too long to write.
  ;; What the code prints is dropped. It is not checked here: code must be
  ;; part of a program the checker accepted.
  (define (sandbox-evaluate code)
    (guard (e (#t #f))
      (let ((value (parameterize ((current-output-port (open-output-string)))
                     (eval-with-timeout code (make-sandbox-env) default-tick-budget))))
        (and (not (eq? value (void)))
             (not (procedure? value))
             (>= (room-after value value-text-limit) 0)
             (->text value)))))

  ;; -----------------------------------------------------------------------
  ;; Tool handler
  ;; -----------------------------------------------------------------------

  ;; JSON schema for the execute_scheme_code tool input.
  (define scheme-eval-schema
    (vector
     (cons "type" "object")
     (cons "properties"
           (vector
            (cons "code"
                  (vector (cons "type" "string")
                          (cons "description"
                                "Scheme source code to validate and execute")))))
     (cons "required" (list "code"))))

  ;; The recalled procedures that a program refused with these violations
  ;; needs: those whose name it uses and neither it nor the checker knows. A
  ;; name the program defines, a local variable and a built-in are known.
  (define (missing-procedures violations)
    (filter (lambda (p) (unbound? (car p) violations)) (recalled-procedures)))

  (define (unbound? name violations)
    (string-contains violations (string-append "  - " name " (unbound)\n")))

  ;; Those of names that a program can call only if a stored procedure of the
  ;; name is loaded. The rest the checker knows, and a call of one runs the
  ;; built-in. One run of the checker for them all.
  (define (names-to-load names)
    (if (null? names)
        '()
        (let ((found (validate-scheme-code
                      (apply string-append (map (lambda (n) (format "~s\n" (string->symbol n))) names)))))
          (if (eq? (car found) 'violations)
              (filter (lambda (n) (unbound? n (cdr found))) names)
              '()))))

  ;; What the checker says of the whole program, code with loaded in front.
  ;; Two of them that keep the same data are refused before it: each would
  ;; have its own copy, and the program would run to a wrong answer.
  (define (validate-whole loaded code)
    (let ((sharing (sharing-procedures loaded code)))
      (if sharing
          (cons 'violations
                (string-append (car sharing) " and " (cadr sharing)
                               " keep the same data, and each would get its own copy of it. "
                               "Call only one of them, or define both in the program.\n"))
          (validate-scheme-code (with-procedures loaded code)))))

  ;; Handle execute_scheme_code tool calls.
  ;; 1. Validate via harness-checker
  ;; 2. If it calls recalled procedures, put them in front and validate the whole
  ;; 3. If safe, eval in sandbox with timeout
  ;; 4. Return JSON result with value and captured output, and the names of
  ;;    the recalled procedures when there are any
  (define (scheme-eval-handler input)
    (let* ((code (json-ref input "code"))
           (alone (validate-scheme-code code))
           (loaded (if (eq? (car alone) 'violations) (missing-procedures (cdr alone)) '()))
           (validation (if (null? loaded) alone (validate-whole loaded code))))
      (define (reply . fields)
        (call-with-string-output-port
         (lambda (p)
           (json-write
            (list->vector
             (append fields (if (null? loaded) '() (list (cons "loaded" (map car loaded))))))
            p))))
      (if (eq? (car validation) 'violations)
          ;; Validation failed — return error with violation details
          (reply (cons "error"
                       (string-append "VIOLATION: Code failed safety check.\n" (cdr validation)))
                 (cons "code" code))
          (guard (exn
                  (#t
                   ;; Eval raised an exception
                   (reply (cons "error"
                                (string-append
                                 "Runtime error: "
                                 (if (message-condition? exn)
                                     (condition-message exn)
                                     (call-with-string-output-port
                                      (lambda (ep) (display exn ep))))))
                          (cons "code" code))))
            ;; Capture stdout output during eval
            (let* ((output-port (open-output-string))
                   (result (parameterize ((current-output-port output-port))
                             (eval-with-timeout (with-procedures loaded code) (make-sandbox-env) default-tick-budget))))
              (when (< (room-after result result-text-limit) 0)
                (error 'execute_scheme_code
                       (format "the result is too long to show, over about ~a characters" result-text-limit)))
              (reply (cons "result" (call-with-string-output-port (lambda (p) (display result p))))
                     (cons "output" (get-output-string output-port))))))))

  ;; -----------------------------------------------------------------------
  ;; Tool constructor
  ;; -----------------------------------------------------------------------

  ;; Create the execute_scheme_code tool, ready for registration.
  (define (scheme-eval-tool)
    (make-tool "execute_scheme_code"
               "Validate and execute Scheme code in a sandboxed environment. Code is checked by the harness-checker safety gate (whitelist, type checking, termination analysis) before execution. Returns the result or violation details."
               scheme-eval-schema
               scheme-eval-handler))

  )
