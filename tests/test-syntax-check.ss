;; test-syntax-check.ss
;; Tests for the syntax pre-pass that runs before every other pass (HC-71).
;;
;; Run with: scheme --libdirs ../src --program test-syntax-check.ss

(import (rnrs)
        (harness-checker syntax-check))

(define pass-count 0)
(define fail-count 0)

(define (assert-equal test-name expected actual)
  (if (equal? expected actual)
      (begin
        (set! pass-count (+ pass-count 1))
        (display "  PASS: ") (display test-name) (newline))
      (begin
        (set! fail-count (+ fail-count 1))
        (display "  FAIL: ") (display test-name) (newline)
        (display "    expected: ") (write expected) (newline)
        (display "    actual:   ") (write actual) (newline))))

(define (read-all source)
  (let ((port (open-string-input-port source)))
    (let loop ((exprs '()))
      (let ((expr (read port)))
        (if (eof-object? expr)
            (reverse exprs)
            (loop (cons expr exprs)))))))

;; The forms reported for source, or the message if check-syntax raised.
(define (malformed-forms source)
  (guard (e (#t (list 'raised (condition-message e))))
    (map malformed-form-form (check-syntax (read-all source)))))

(define (assert-malformed test-name source expected-form)
  (assert-equal test-name (list expected-form) (malformed-forms source)))

(define (assert-well-formed test-name source)
  (assert-equal test-name '() (malformed-forms source)))

(display "Test group: malformed forms") (newline)

;; gemma4:31b-cloud's HumanEval_16 escape program, cut down. It made the
;; whitelist walker raise "car: let is not a pair".
(assert-malformed "named let whose bindings are a let form"
                  "(define (f s) (let begin-unsafe (let ((err 1)) err)))"
                  '(let begin-unsafe (let ((err 1)) err)))
(assert-malformed "let binding that is not a pair" "(let (x) x)" '(let (x) x))
(assert-malformed "let binding without a value" "(let ((x)) x)" '(let ((x)) x))
(assert-malformed "let bindings as an improper list" "(let ((x 1) . y) x)"
                  '(let ((x 1) . y) x))
(assert-malformed "letrec binding that is not a pair" "(letrec (x) x)" '(letrec (x) x))
(assert-malformed "do binding that is not a pair" "(do (x) (#t 1))" '(do (x) (#t 1)))
(assert-malformed "guard clause that is a symbol" "(guard x 1)" '(guard x 1))
(assert-malformed "lambda without formals" "(lambda)" '(lambda))
(assert-malformed "define without a name" "(define)" '(define))
(assert-malformed "if without operands" "(if)" '(if))
(assert-malformed "improper call" "(define (g) (f . 1))" '(f . 1))
(assert-malformed "improper cond clause" "(cond (a . b))" '(cond (a . b)))
(assert-malformed "improper case clause" "(case 1 ((1) . 2))" '((1) . 2))

(let ((errors (check-syntax (read-all "(lambda)"))))
  (assert-equal "the message is Chez's" '("invalid syntax")
                (map malformed-form-message errors)))

(assert-equal "each malformed top-level form is reported"
              '((if) (lambda))
              (malformed-forms "(if) (define x 1) (lambda)"))

(display "Test group: well-formed programs") (newline)

(assert-well-formed "definitions, named let and a rest parameter"
                    "(define x 1) (define (f a . b) (let loop ((i 0)) (if (< i 3) (loop (+ i 1)) (list a b x)))) (f 1 2)")
(assert-well-formed "do, let-values, case, guard and parameterize"
                    "(do ((i 0 (+ i 1))) ((= i 3) i)) (let-values (((a b) (values 1 2))) a) (case 1 ((1) 'one) (else 'other)) (guard (e (#t 0)) 1) (parameterize ((p 1)) 2)")
(assert-well-formed "unbound names are left to the whitelist" "(load \"x\") (system \"y\")")
(assert-well-formed "a keyword bound as a parameter" "(define (f quote) (quote system))")
(assert-well-formed "dotted pairs inside quote" "'(a . b) `(a . ,(b))")

;; library is not a core form. Expanded as a call, it put every define in
;; its body in expression context: three stored programs were reported as
;; "invalid context for definition" that Chez itself accepts.
(assert-well-formed "definitions inside a library body"
                    "(library (m) (export f) (import (rnrs)) (define (f x) (define y x) y) (f 1))")
(assert-malformed "malformed form inside a library body"
                  "(library (m) (export f) (import (rnrs)) (define (f) (let (x) x)))"
                  '(let (x) x))
(assert-malformed "library without export and import" "(library (m))" '(library (m)))
(assert-well-formed "library with an empty body" "(library (m) (export) (import (rnrs)))")

;; The passes give and and or meaning, so they are keywords here as in
;; Chez, and set! on a keyword is invalid syntax.
(assert-malformed "set! on and" "(set! and 1)" '(set! and 1))
(assert-malformed "set! on or" "(set! or 1)" '(set! or 1))

(display "Test group: program macros do not run") (newline)

;; define-syntax and let-syntax are not in the expansion environment, so
;; a transformer is a call to an unbound name, not code that runs.
(let ((marker "/tmp/hc71-syntax-check-marker"))
  (when (file-exists? marker) (delete-file marker))
  (check-syntax (read-all (string-append
                           "(define-syntax m (lambda (x) (system \"touch " marker "\") 1)) (m)"
                           " (let-syntax ((n (lambda (x) (system \"touch " marker "\") 1))) (n))")))
  (assert-equal "no transformer ran" #f (file-exists? marker)))

(newline)
(display "Results: ") (display pass-count) (display " passed, ")
(display fail-count) (display " failed") (newline)
(exit (if (= fail-count 0) 0 1))
