;; main.ss
;; CLI entry point for the whitelist checker, type checker, and termination analysis.
;;
;; Usage:
;;   scheme --libdirs src:<packrat-extended-path>:<packrat-examples-path> --program src/main.ss [--no-types] [--no-termination] [--termination-depth N] [--tool-schemas <path>] <source-file> <whitelist-file> [<type-signatures-file>]
;;
;; Flags:
;;   --no-types             Skip the type passes (pass 1 constraints, pass 2 type check).
;;                          Signatures still reach termination analysis, but pass 1's
;;                          inferred parameter types do not.
;;   --no-termination       Disable termination analysis pass (enabled by default)
;;   --termination-depth N  Block programs with more than N definitions (emits definition-limit-exceeded violation)
;;   --tool-schemas <path>  Load tool JSON Schemas from file, merge with type signatures
;;
;; Exit code 0 if no violations, 1 if violations found.

(import (rnrs)
        (harness-checker whitelist-checker)
        (harness-checker types)
        (harness-checker pass1-constraints)
        (harness-checker type-infer)
        (harness-checker termination)
        (harness-checker schema-registry)
        (harness-checker type-env-builder)
        (harness-checker syntax-check)
        (only (harness-checker peg-walker) chez-syntax?)
        (only (chezscheme) print-graph parameterize display-condition))

;; Flags that consume the next argument as their value
(define flags-with-value '("--termination-depth" "--tool-schemas"))

;; Extract --flags from args, returning (flags . positional-args)
;; Flags listed in flags-with-value consume the following argument as a value,
;; stored as (flag . value) in the flags list.
(define (parse-flags args)
  (let loop ((remaining (cdr args))  ;; skip program name
             (flags '())
             (positional '()))
    (cond
      ((null? remaining)
       (cons flags (reverse positional)))
      ((and (string? (car remaining))
            (> (string-length (car remaining)) 2)
            (char=? (string-ref (car remaining) 0) #\-)
            (char=? (string-ref (car remaining) 1) #\-))
       (if (and (member (car remaining) flags-with-value)
                (pair? (cdr remaining)))
           ;; Flag with value: consume next arg
           (loop (cddr remaining)
                 (cons (cons (car remaining) (cadr remaining)) flags)
                 positional)
           ;; Boolean flag
           (loop (cdr remaining)
                 (cons (car remaining) flags)
                 positional)))
      (else
       (loop (cdr remaining)
             flags
             (cons (car remaining) positional))))))

;; Look up a flag-with-value from the parsed flags list.
;; Returns the string value or #f if not present.
(define (get-flag-value flags flag-name)
  (let loop ((remaining flags))
    (cond
      ((null? remaining) #f)
      ((and (pair? (car remaining))
            (string=? (caar remaining) flag-name))
       (cdar remaining))
      (else (loop (cdr remaining))))))

;; Check if a boolean flag is present in the flags list.
(define (has-flag? flags flag-name)
  (let loop ((remaining flags))
    (cond
      ((null? remaining) #f)
      ((and (string? (car remaining))
            (string=? (car remaining) flag-name)) #t)
      (else (loop (cdr remaining))))))

(define (main args)
  (let* ((parsed (parse-flags args))
         (flags (car parsed))
         (positional (cdr parsed))
         (types-enabled? (not (has-flag? flags "--no-types")))
         (termination-enabled? (not (has-flag? flags "--no-termination")))
         (termination-depth-str (get-flag-value flags "--termination-depth"))
         (termination-depth (if termination-depth-str
                                (string->number termination-depth-str)
                                #f))
         (tool-schemas-path (get-flag-value flags "--tool-schemas")))
    (when (< (length positional) 2)
      (display "Usage: scheme --libdirs src --program src/main.ss [--no-types] [--no-termination] [--termination-depth N] [--tool-schemas <path>] <source-file> <whitelist-file> [<type-signatures-file>]")
      (newline)
      (exit 1))
    (let* ((source-path (car positional))
           (whitelist-path (cadr positional))
           (signatures-path (if (> (length positional) 2) (caddr positional) #f))
           (source-str (read-source-file source-path))
           (exprs (read-or-report source-str))
           (whitelist (load-whitelist whitelist-path))
           ;; Runs first: the passes below assume well-formed forms (HC-71).
           (unchecked (check-syntax-or-report exprs whitelist))
           (wl-violations (reject-unchecked unchecked (check-expressions exprs whitelist))))

    ;; Report whitelist violations
    (unless (null? wl-violations)
      (display "WHITELIST VIOLATIONS:") (newline)
      (for-each
       (lambda (v)
         (display "  - ")
         (display (wl-violation-identifier v))
         (display " (")
         (display (wl-violation-context v))
         (display ")")
         (newline))
       wl-violations))

    ;; The passes below take Chez syntax apart by its grammar, and the
    ;; syntax pass only checks what the whitelist allows. So stop on any
    ;; syntax the whitelist rejects or the program binds (HC-79, HC-85).
    (when (exists syntax-wl-violation? wl-violations)
      (display (length wl-violations))
      (display " violation(s) total.") (newline)
      (exit 1))

    ;; Load type signatures once if provided (shared by type checker and termination analysis)
    ;; Merge with tool schemas if --tool-schemas is specified
    (let ((signatures (let ((base-sigs (if signatures-path
                                           (load-type-signatures signatures-path)
                                           '()))
                            (tool-sigs (if tool-schemas-path
                                           (load-tool-schemas tool-schemas-path)
                                           '())))
                        ;; Tool schemas first: assq finds first match, so tool-specific
                        ;; types take precedence over base signatures
                        (append tool-sigs base-sigs))))

    ;; Run type checker if any type information is available
    (let ((type-errors '())
          (constraint-errors '())
          (param-types '()))
      (when (and types-enabled? (not (null? signatures)))
        (let* (;; Pass 1: infer parameter constraints
               (pass1-result (infer-param-constraints exprs signatures))
               (p1-types (car pass1-result))
               (param-arities (cadr pass1-result))
               (p1-errors (caddr pass1-result))
               ;; Pass 2: type inference and call-site checking
               (p2-errors (check-types exprs signatures p1-types param-arities)))
          (set! param-types p1-types)
          (set! constraint-errors p1-errors)
          (set! type-errors p2-errors)))

      ;; Report constraint errors (Pass 1)
      (unless (null? constraint-errors)
        (display "CONSTRAINT ERRORS:") (newline)
        (for-each
         (lambda (err)
           (display "  - parameter '")
           (display (constraint-error-param err))
           (display "' has contradictory constraints: ")
           (let ((types (constraint-error-constraints err)))
             (let loop ((remaining types) (first? #t))
               (when (pair? remaining)
                 (unless first? (display " vs "))
                 (display (type->string (car remaining)))
                 (loop (cdr remaining) #f))))
           (newline)
           (let ((sources (constraint-error-sources err)))
             (for-each
              (lambda (src)
                (display "      from: ")
                (write src)
                (newline))
              sources)))
         constraint-errors))

      ;; Report type errors (Pass 2)
      (unless (null? type-errors)
        (display "TYPE ERRORS:") (newline)
        (for-each
         (lambda (err)
           (case (type-error-kind err)
             ((arity)
              (display "  - ")
              (display (type-error-function err))
              (display ": expected ")
              (display (type-error-expected err))
              (display " argument(s), got ")
              (display (type-error-actual err))
              (newline)
              (display "      at: ")
              (write (type-error-expr err))
              (newline))
             ((type-mismatch)
              (display "  - ")
              (display (type-error-function err))
              (display " argument ")
              (display (type-error-position err))
              (display ": expected ")
              (display (type-error-expected err))
              (display ", got ")
              (display (type-error-actual err))
              (newline)
              (display "      at: ")
              (write (type-error-expr err))
              (newline))))
         type-errors))

      ;; Build per-function param-types for termination analysis by merging:
      ;;   1. Function signature-derived parameter types
      ;;   2. Pass 1 inferred parameter types (higher priority)
      ;; The global type-env is the raw signatures alist (function-level types).
      ;; param-types provides per-function scoping: each function's bindings are
      ;; prepended to type-env when analyzing that function's body.
      (let* ((merged-param-types (build-type-env exprs signatures param-types))
             (type-env signatures)
             (term-violations '()))
        (when termination-enabled?
          (let ((tv (if termination-depth
                        (check-termination exprs type-env merged-param-types termination-depth)
                        (check-termination exprs type-env merged-param-types))))
            (set! term-violations tv)))

        ;; Report termination violations
        (unless (null? term-violations)
          (display "TERMINATION VIOLATIONS:") (newline)
          (for-each
           (lambda (v)
             (display "    - ")
             (display (termination-violation-kind v))
             (display ": ")
             (display (termination-violation-reason v))
             (newline)
             (display "        at: ")
             (write (termination-violation-expr v))
             (newline))
           term-violations))

      ;; Final summary and exit
      (let ((total-violations (+ (length wl-violations)
                                 (length constraint-errors)
                                 (length type-errors)
                                 (length term-violations))))
        (if (= total-violations 0)
            (begin
              (display "OK: No violations found.") (newline)
              (exit 0))
            (begin
              (display total-violations)
              (display " violation(s) total.") (newline)
              (exit 1))))))))))

;; Is v about Chez syntax? import is exempt: the passes handle it, and stopping
;; would hide their findings from every program that opens with one.
(define (syntax-wl-violation? v)
  (let ((id (wl-violation-identifier v)))
    (and (chez-syntax? id) (not (eq? id 'import)))))

;; The whitelist violations, with one for a form the syntax pass left unchecked
;; unless they already name some syntax. The whitelist pass reads a body as one
;; scope, so a later define there can hide the syntax Chez met (HC-134). Only
;; the first name is sure: a definition in an unchecked form is not in effect
;; for the forms after it.
(define (reject-unchecked unchecked wl-violations)
  (if (or (null? unchecked) (exists syntax-wl-violation? wl-violations))
      wl-violations
      (cons (make-wl-violation (car unchecked) 'syntax-not-whitelisted) wl-violations)))

;; The names of the syntax that left a form unchecked.
(define (check-syntax-or-report exprs whitelist)
  (let-values (((errors unchecked) (check-syntax exprs whitelist)))
    (report-syntax-errors errors)
    unchecked))

;; Report forms Chez's expander rejects and exit 1, since no other pass
;; can walk them.
(define (report-syntax-errors errors)
  (unless (null? errors)
    (display "SYNTAX VIOLATIONS:") (newline)
    (for-each
     (lambda (e)
       (display "  - ")
       (display (malformed-form-message e))
       (display ": ")
       ;; A cyclic form prints as #0=(f . #0#) rather than forever (HC-80).
       (parameterize ((print-graph #t))
         (write (malformed-form-form e)))
       (newline))
     errors)
    (display (length errors))
    (display " violation(s) total.") (newline)
    (exit 1)))

;; Read the source, or report the reader's error and exit 1, since no
;; pass can run on a source that does not read (HC-91).
(define (read-or-report source-str)
  (guard (e ((lexical-violation? e)
             (display "READER ERROR:") (newline)
             (display "  - ")
             (display-condition e)
             (newline)
             (display "1 violation(s) total.") (newline)
             (exit 1)))
    (read-all-expressions source-str)))

;; Read source file contents as a string
(define (read-source-file path)
  (let* ((port (open-input-file path))
         (content (get-string-all port)))
    (close-port port)
    content))

(main (command-line))
