;; test-syntax-check.ss
;; Tests for the syntax pre-pass that runs before every other pass (HC-71).
;;
;; Run with: scheme --libdirs ../src:<path-to-packrat-extended> --program test-syntax-check.ss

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
    (map malformed-form-form (syntax-errors source '()))))

(define (syntax-errors source whitelist)
  (let-values (((errors unchecked) (check-syntax (read-all source) whitelist)))
    errors))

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

(let ((errors (syntax-errors "(lambda)" '())))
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

;; Each core form is read as itself: a malformed form inside it is found.
(for-each
 (lambda (source) (assert-malformed (string-append "malformed form inside " source) source '(if)))
 '("(define x (if))" "(lambda () (if))" "(let ((x (if))) x)" "(letrec ((x (if))) x)"
   "(letrec* ((x (if))) x)" "(let* ((x (if))) x)" "(case-lambda (() (if)))"
   "(do ((i (if))) (#t))" "(let-values (((a) (if))) a)"
   "(case 1 (else (if)))" "(guard (e (else (if))) 1)" "(parameterize ((p (if))) 1)"
   "(set! x (if))" "(define x (begin (if)))" "(if (if) 1 2)" "(cond (1 => (if)))"
   "(when 1 (if))" "(unless 1 (if))" "(and 1 (if))" "(or 1 (if))"))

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

;; HC-80: the reader accepts datum labels, so #0=(f . #0#) is a cyclic
;; list. expand ran out of memory on it. Compared by message, because
;; writing a cyclic form on failure would not terminate either.
(define (malformed-messages source)
  (guard (e (#t (list 'raised (condition-message e))))
    (map malformed-form-message (syntax-errors source '()))))

(define (assert-cyclic test-name source)
  (assert-equal test-name '("cyclic datum") (malformed-messages source)))

(display "Test group: cyclic data") (newline)

(assert-cyclic "cyclic top-level call" "#0=(f . #0#)")
(assert-cyclic "cyclic car" "#0=(#0#)")
(assert-cyclic "cyclic list inside a definition" "(define (g) #0=(h . #0#))")
(assert-cyclic "cyclic quoted literal" "(f '#0=(1 . #0#))")
(assert-cyclic "cyclic vector" "(define v '#0=#(1 #0#))")
(assert-cyclic "cyclic box" "(define b '#0=#&#0#)")
(assert-cyclic "cyclic form inside a library body"
               "(library (m) (export) (import (rnrs)) #0=(f . #0#))")
(assert-cyclic "cyclic library form" "#0=(library (m) (export) (import (rnrs)) . #0#)")
(assert-equal "one report per cyclic form, others still checked"
              '("cyclic datum" "invalid syntax")
              (malformed-messages "(define x 1) #0=(f . #0#) (if)"))
(let ((errors (syntax-errors "#0=(f . #0#)" '())))
  (assert-equal "the report keeps the form itself" #t
                (let ((form (malformed-form-form (car errors))))
                  (and (pair? form) (eq? (car form) 'f) (eq? (cdr form) form)))))
(assert-well-formed "shared structure that is not cyclic" "(list '#0=(a b) '#0# '#1=#(1) '#1#)")
(assert-well-formed "a label on an atom" "(list '#0=x '#0#)")

;; HC-134: syntax missing from the expansion environment was read as a call,
;; so data inside it was reported as "invalid syntax". Chez runs each of these.
(display "Test group: Chez syntax that is not a core form") (newline)

(assert-well-formed "an empty list in a quasiquote template" "(define (f x) `(,x ()))")
(assert-well-formed "dotted pairs in a quasiquote template" "(define ops `((+ . 1) (- . 1)))")
(assert-well-formed "unquote-splicing before a dotted tail" "(define (f x) `(1 ,@x . 2))")
(assert-malformed "malformed form in an unquote" "(define (f x) `(1 ,(if)))" '(if))
(assert-malformed "malformed form in an unquote-splicing" "(define (f x) `(1 ,@(if)))" '(if))
(assert-malformed "unquote outside a template" "(define (f x) ,x)" '(unquote x))
(assert-well-formed "a macro with no literals, and its uses"
                    "(define-syntax m (syntax-rules () ((_ a) 'a))) (m ()) (define (f) (m (1 . 2)))")
(assert-well-formed "a macro defined in Chez's procedure form"
                    "(define-syntax (m x) #'1) (m ())")
(assert-well-formed "a macro defined in a top-level begin, after other syntax"
                    "(begin (assert #t) (define-syntax m (syntax-rules () ((_ a) 1)))) (m ())")
(assert-well-formed "a macro defined in a body, before a definition"
                    "(define (f) (define-syntax m (syntax-rules () ((_ a) (define a 1)))) (m x) (define y ()) y)")
(assert-well-formed "let-syntax with no bindings" "(let-syntax () 1)")
(assert-well-formed "a record definition before another definition"
                    "(define (f) (define-record-type p (fields) (parent-rtd () . 1)) (define x 1) x)")
(assert-malformed "a malformed form outside the macro's scope"
                  "(define (f) (define-syntax m (syntax-rules ())) 1) (m ())" '())
(assert-malformed "a malformed form after a macro definition"
                  "(define-syntax m (syntax-rules ())) (define (f) (if))" '(if))
(assert-malformed "a program's own name for Chez syntax is a call"
                  "(define (assert x) x) (assert (if))" '(if))
(assert-malformed "import does not hide a malformed form"
                  "(define (f) (import (rnrs)) (if))" '(if))
(assert-equal "each malformed form in a top-level begin is reported"
              '((if) (lambda))
              (malformed-forms "(begin (if) (define x 1) (lambda))"))

;; The later passes read whitelisted syntax as a call, so this one does too.
(define (malformed-if-allowed allowed source)
  (map malformed-form-form (syntax-errors source allowed)))
(assert-equal "a malformed form inside whitelisted syntax"
              '((if)) (malformed-if-allowed '(assert) "(define (f) (assert (if)))"))
(assert-equal "a malformed form inside whitelisted syntax in a library"
              '((if)) (malformed-if-allowed
                       '(assert) "(library (m) (export f) (import (rnrs)) (define (f) (assert (if))))"))
(assert-equal "other syntax is still left to the whitelist pass"
              '() (malformed-if-allowed '(assert) "(define (f) (time (if)))"))
(assert-equal "whitelisted let*-values is a call, as the whitelist pass reads it"
              '((quote)) (malformed-if-allowed '(let*-values)
                                               "(define (f) (let*-values (((quote) (values list))) '(g)))"))
(assert-equal "whitelisted define-syntax is a call"
              '(()) (malformed-if-allowed '(define-syntax syntax-rules)
                                          "(define-syntax m (syntax-rules () ((_ a) 1)))"))

;; A form left unchecked is named, so main.ss can stop on it (HC-134).
(define (unchecked-names source whitelist)
  (let-values (((errors unchecked) (check-syntax (read-all source) whitelist)))
    unchecked))
(define (assert-unchecked test-name source expected)
  (assert-equal test-name expected (unchecked-names source '())))
(assert-unchecked "every form is checked" "(define (f x) (if x 1 (g x))) (if)" '())
(assert-unchecked "syntax a later define in the body hides"
                  "(define (f) (assert (if)) (define (assert x) x) 1)" '(assert))
(assert-unchecked "one name for each unchecked form, in order"
                  "(time 1) (define x 1) (begin (assert 1) (time 2))" '(time assert time))
(assert-unchecked "a program's macro counts as define-syntax"
                  "(define (f) (define-syntax m (syntax-rules ())) (m))" '(define-syntax))
(assert-unchecked "a macro in procedure form counts as define-syntax"
                  "(define-syntax (m x) 1) (m)" '(define-syntax))
(assert-unchecked "let*-values, which the whitelist pass does not take apart"
                  "(define (f) (let*-values (((a . b) (values 1 2))) a))" '(let*-values))
(assert-unchecked "define-syntax without a name" "(define-syntax)" '(define-syntax))
(assert-unchecked "a library body, between other forms"
                  "(time 1) (library (m) (export) (import (rnrs)) (assert 1)) (time 2)"
                  '(time assert time))
(assert-equal "whitelisted syntax is checked" '()
              (unchecked-names "(define (f) (assert 1))" '(assert)))

(display "Test group: program macros do not run") (newline)

;; A program's transformer is replaced before the expander can call it.
(let ((marker "/tmp/hc71-syntax-check-marker"))
  (when (file-exists? marker) (delete-file marker))
  (check-syntax (read-all (string-append
                           "(define-syntax m (lambda (x) (system \"touch " marker "\") 1)) (m)"
                           " (define-syntax (k x) (system \"touch " marker "\") 1) (k)"
                           " (let-syntax ((n (lambda (x) (system \"touch " marker "\") 1))) (n))"))
                '())
  (assert-equal "no transformer ran" #f (file-exists? marker)))

(newline)
(display "Results: ") (display pass-count) (display " passed, ")
(display fail-count) (display " failed") (newline)
(exit (if (= fail-count 0) 0 1))
