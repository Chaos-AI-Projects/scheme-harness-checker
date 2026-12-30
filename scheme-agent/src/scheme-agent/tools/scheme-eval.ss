;; scheme-eval.ss
;; Safety-gated Scheme code execution tool for scheme-agent.
;;
;; Validates LLM-generated code via harness-checker, then evaluates
;; approved code in a sandboxed environment with timeout protection.

(library (scheme-agent tools scheme-eval)
  (export scheme-eval-tool make-sandbox-env sandbox-evaluate)
  (import (chezscheme)
          (scheme-agent tool-registry)
          (scheme-agent safety)
          (scheme-agent llm-client)
          (chaos json))

  ;; -----------------------------------------------------------------------
  ;; Sandbox environment
  ;; -----------------------------------------------------------------------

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
     (cons 'string-contains
           (lambda (haystack needle)
             (let ((hlen (string-length haystack))
                   (nlen (string-length needle)))
               (let loop ((i 0))
                 (cond
                   ((> (+ i nlen) hlen) #f)
                   ((string=? (substring haystack i (+ i nlen)) needle) i)
                   (else (loop (+ i 1))))))))))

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

  (define (->text value) (call-with-string-output-port (lambda (p) (write value p))))

  ;; What is left of room, a count of characters, once value is written;
  ;; below 0 when it does not fit. It stops there, before the write, because
  ;; a small value whose parts are shared can be endless to write out.
  (define (room-after value room)
    (cond ((< room 0) room)
          ((pair? value) (room-after (cdr value) (room-after (car value) (- room 1))))
          ((vector? value) (room-after (vector->list value) (- room 1)))
          (else (- room (string-length (->text value))))))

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

  ;; Handle execute_scheme_code tool calls.
  ;; 1. Validate via harness-checker
  ;; 2. If safe, eval in sandbox with timeout
  ;; 3. Return JSON result with value and captured output
  (define (scheme-eval-handler input)
    (let ((code (json-ref input "code")))
      ;; Step 1: validate
      (let ((validation (validate-scheme-code code)))
        (if (eq? (car validation) 'violations)
            ;; Validation failed — return error with violation details
            (call-with-string-output-port
             (lambda (p)
               (json-write
                (vector (cons "error"
                              (string-append "VIOLATION: Code failed safety check.\n"
                                             (cdr validation)))
                        (cons "code" code))
                p)))
            ;; Step 2: eval in sandbox
            (let ((env (make-sandbox-env)))
              (guard (exn
                      (#t
                       ;; Eval raised an exception
                       (call-with-string-output-port
                        (lambda (p)
                          (json-write
                           (vector (cons "error"
                                         (string-append
                                          "Runtime error: "
                                          (if (message-condition? exn)
                                              (condition-message exn)
                                              (call-with-string-output-port
                                               (lambda (ep) (display exn ep))))))
                                   (cons "code" code))
                           p)))))
                ;; Capture stdout output during eval
                (let* ((output-port (open-output-string))
                       (result (parameterize ((current-output-port output-port))
                                 (eval-with-timeout code env default-tick-budget)))
                       (output (get-output-string output-port))
                       (result-str (call-with-string-output-port
                                    (lambda (p) (display result p)))))
                  (call-with-string-output-port
                   (lambda (p)
                     (json-write
                      (vector (cons "result" result-str)
                              (cons "output" output))
                      p))))))))))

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
