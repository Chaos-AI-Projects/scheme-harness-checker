;; test-whitelist-checker.ss
;; Tests for the whitelist checker's abstract evaluator and identifier collection.
;;
;; Run with: scheme --libdirs ../src --program test-whitelist-checker.ss

(import (rnrs) (harness-checker whitelist-checker)
        (only (harness-checker peg-walker) chez-syntax?))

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

(define (assert-violations-empty test-name violations)
  (assert-equal test-name '() (map wl-violation-identifier violations)))

(define (assert-violations test-name expected-ids violations)
  (let ((actual-ids (map wl-violation-identifier violations)))
    (assert-equal test-name
                  (list-sort symbol<? expected-ids)
                  (list-sort symbol<? actual-ids))))

(define (symbol<? a b)
  (string<? (symbol->string a) (symbol->string b)))

;; --- Test: basic define binds the name ---
(display "Test group: define") (newline)

(let ((violations (check-source "(define x 42) x" '())))
  (assert-violations-empty "define binds variable" violations))

(let ((violations (check-source "(define (f a b) (+ a b)) (f 1 2)" '(+))))
  (assert-violations-empty "define function binds name and params" violations))

(let ((violations (check-source "(define (f x) (g x))" '())))
  (assert-violations "unbound function in body" '(g) violations))

;; --- Test: lambda ---
(display "Test group: lambda") (newline)

(let ((violations (check-source "((lambda (x) x) 42)" '())))
  (assert-violations-empty "lambda binds params" violations))

(let ((violations (check-source "((lambda (x) (+ x 1)) 42)" '(+))))
  (assert-violations-empty "lambda with whitelisted +" violations))

(let ((violations (check-source "((lambda (x) (+ x 1)) 42)" '())))
  (assert-violations "lambda uses unwhitelisted +" '(+) violations))

(let ((violations (check-source "(lambda args (apply + args))" '(apply +))))
  (assert-violations-empty "lambda rest parameter" violations))

;; --- Test: let ---
(display "Test group: let") (newline)

(let ((violations (check-source "(let ((x 1) (y 2)) (+ x y))" '(+))))
  (assert-violations-empty "let binds variables" violations))

(let ((violations (check-source "(let ((x 1)) (+ x y))" '(+))))
  (assert-violations "let does not bind y" '(y) violations))

;; named let
(let ((violations (check-source
                   "(let loop ((n 10) (acc 0)) (if (zero? n) acc (loop (- n 1) (+ acc n))))"
                   '(zero? - +))))
  (assert-violations-empty "named let binds loop and params" violations))

;; --- Test: letrec ---
(display "Test group: letrec") (newline)

(let ((violations (check-source
                   "(letrec ((even? (lambda (n) (if (= n 0) #t (odd? (- n 1))))) (odd? (lambda (n) (if (= n 0) #f (even? (- n 1)))))) (even? 10))"
                   '(= -))))
  (assert-violations-empty "letrec mutual recursion" violations))

;; --- Test: nested scoping ---
(display "Test group: nested scoping") (newline)

(let ((violations (check-source
                   "(define (outer x) (let ((y (+ x 1))) (define (inner z) (* y z)) (inner y)))"
                   '(+ *))))
  (assert-violations-empty "nested define inside let" violations))

;; --- Test: top-level body defines are mutually visible ---
(display "Test group: top-level mutual visibility") (newline)

(let ((violations (check-source
                   "(define (f x) (g x)) (define (g x) (* x 2))"
                   '(*))))
  (assert-violations-empty "top-level defines see each other" violations))

;; --- Test: forbidden forms ---
(display "Test group: forbidden forms") (newline)

(let ((violations (check-source "(define-syntax my-macro (syntax-rules () ((my-macro x) x)))" '())))
  (assert-violations "define-syntax is flagged"
                     '(define-syntax syntax-rules)
                     violations))

;; --- Test: set! ---
(display "Test group: set!") (newline)

(let ((violations (check-source "(define x 0) (set! x 1)" '())))
  (assert-violations-empty "set! on bound variable" violations))

(let ((violations (check-source "(set! x 1)" '())))
  (assert-violations "set! on unbound variable" '(x) violations))

;; --- Test: quote is not walked ---
(display "Test group: quote") (newline)

(let ((violations (check-source "'(dangerous-fn evil system)" '())))
  (assert-violations-empty "quoted symbols are not checked" violations))

;; --- Test: do ---
(display "Test group: do") (newline)

(let ((violations (check-source
                   "(do ((i 0 (+ i 1))) ((= i 10) i) (display i))"
                   '(+ = display))))
  (assert-violations-empty "do binds iteration vars" violations))

(let ((violations (check-source
                   "(do ((i 0 (+ i 1)) (j 10 (- j 1))) ((= i j) (+ i j)) (display i) (display j))"
                   '(+ - = display))))
  (assert-violations-empty "do multiple bindings" violations))

(let ((violations (check-source
                   "(do ((i 0 (+ i 1))) ((= i n)) (display i))"
                   '(+ = display))))
  (assert-violations "do body references unbound n" '(n) violations))

;; --- Test: let-values ---
(display "Test group: let-values") (newline)

(let ((violations (check-source
                   "(let-values (((a b) (values 1 2))) (+ a b))"
                   '(+ values))))
  (assert-violations-empty "let-values binds variables" violations))

(let ((violations (check-source
                   "(let-values (((x y z) (get-coords))) (+ x y z))"
                   '(+ get-coords))))
  (assert-violations-empty "let-values with 3 bindings" violations))

(let ((violations (check-source
                   "(let-values (((a b) (values 1 2))) (+ a b c))"
                   '(+ values))))
  (assert-violations "let-values does not bind c" '(c) violations))

;; --- Test: case ---
(display "Test group: case") (newline)

(let ((violations (check-source
                   "(case x ((foo bar) 1) ((baz) 2) (else 3))"
                   '())))
  (assert-violations "case key expr unbound but datums not flagged" '(x) violations))

(let ((violations (check-source
                   "(define x 5) (case x ((1 2 3) (display \"low\")) ((4 5 6) (display \"mid\")) (else (display \"high\")))"
                   '(display))))
  (assert-violations-empty "case with bound key and whitelisted body" violations))

(let ((violations (check-source
                   "(case (get-val) ((alpha beta gamma) (process alpha)) (else (fallback)))"
                   '(get-val process fallback))))
  (assert-violations "case datum symbols not walked as expressions" '(alpha) violations))

;; Verify datums that are symbols don't get flagged
(let ((violations (check-source
                   "(define v 1) (case v ((red green blue) \"color\") ((circle square) \"shape\"))"
                   '())))
  (assert-violations-empty "case datum symbols ignored entirely" violations))

;; --- Test: realistic LLM-generated code ---
(display "Test group: realistic LLM code") (newline)

(let ((violations (check-source
                   "(define (fibonacci n)
                      (let loop ((i 0) (a 0) (b 1))
                        (if (= i n)
                            a
                            (loop (+ i 1) b (+ a b)))))
                    (display (fibonacci 10))
                    (newline)"
                   '(= + display newline))))
  (assert-violations-empty "fibonacci with named let" violations))

(let ((violations (check-source
                   "(define (quicksort lst)
                      (if (null? lst)
                          '()
                          (let ((pivot (car lst))
                                (rest (cdr lst)))
                            (append
                              (quicksort (filter (lambda (x) (< x pivot)) rest))
                              (list pivot)
                              (quicksort (filter (lambda (x) (>= x pivot)) rest))))))"
                   '(null? car cdr append filter < >= list))))
  (assert-violations-empty "quicksort uses only whitelisted fns" violations))

;; quicksort with dangerous function
(let ((violations (check-source
                   "(define (bad-sort lst) (system \"rm -rf /\") lst)"
                   '())))
  (assert-violations "dangerous system call detected" '(system) violations))

;; --- Test: let* ---
(display "Test group: let*") (newline)

(let ((violations (check-source "(let* ((x 1) (y (+ x 1))) (+ x y))" '(+))))
  (assert-violations-empty "let* sequential binding" violations))

(let ((violations (check-source "(let* ((x 1) (y (+ x 1)) (z (+ x y))) z)" '(+))))
  (assert-violations-empty "let* three sequential bindings" violations))

(let ((violations (check-source "(let* ((x 1)) (+ x y))" '(+))))
  (assert-violations "let* does not bind y" '(y) violations))

;; --- Test: letrec* ---
(display "Test group: letrec*") (newline)

(let ((violations (check-source
                   "(letrec* ((even? (lambda (n) (if (= n 0) #t (odd? (- n 1))))) (odd? (lambda (n) (if (= n 0) #f (even? (- n 1)))))) (even? 10))"
                   '(= -))))
  (assert-violations-empty "letrec* mutual recursion" violations))

;; --- Test: when/unless ---
(display "Test group: when/unless") (newline)

(let ((violations (check-source "(define x 5) (when (> x 0) (display x))" '(> display))))
  (assert-violations-empty "when with bound variable" violations))

(let ((violations (check-source "(define x 5) (unless (> x 0) (display x))" '(> display))))
  (assert-violations-empty "unless with bound variable" violations))

(let ((violations (check-source "(when flag (action))" '(action))))
  (assert-violations "when with unbound test" '(flag) violations))

;; --- Test: case-lambda ---
(display "Test group: case-lambda") (newline)

(let ((violations (check-source
                   "(define f (case-lambda ((x) (+ x 1)) ((x y) (+ x y))))"
                   '(+))))
  (assert-violations-empty "case-lambda binds params per clause" violations))

(let ((violations (check-source
                   "(define f (case-lambda (() 0) ((x) x) ((x y) (+ x y)) ((x y . rest) (apply + x y rest))))"
                   '(+ apply))))
  (assert-violations-empty "case-lambda multiple arities with rest" violations))

(let ((violations (check-source
                   "(define f (case-lambda ((x) (+ x z))))"
                   '(+))))
  (assert-violations "case-lambda unbound in body" '(z) violations))

;; --- Test: parameterize ---
(display "Test group: parameterize") (newline)

(let ((violations (check-source
                   "(define my-param (make-parameter 10)) (parameterize ((my-param 20)) (my-param))"
                   '(make-parameter))))
  (assert-violations-empty "parameterize with bound parameter" violations))

(let ((violations (check-source
                   "(parameterize ((current-output-port (open-string-output-port))) (display \"hi\"))"
                   '(current-output-port open-string-output-port display))))
  (assert-violations-empty "parameterize with whitelisted functions" violations))

;; --- Test: guard ---
;; --- Test: cond ---
(display "Test group: cond") (newline)

;; HC-57: else and => are cond syntax, not identifiers to look up
(let ((violations (check-source
                   "(define (f x) (cond ((= x 1) 1) (else 2)))"
                   '(=))))
  (assert-violations-empty "cond else is not an identifier" violations))

(let ((violations (check-source
                   "(define (f x) (cond ((= x 1) 1) (else (g x))))"
                   '(=))))
  (assert-violations "cond else body is still walked" '(g) violations))

(let ((violations (check-source
                   "(define (f x al) (cond ((assv x al) => cdr) (else 0)))"
                   '(assv cdr))))
  (assert-violations-empty "cond => is not an identifier" violations))

(let ((violations (check-source
                   "(define (f x) (cond ((h x) => k)))"
                   '())))
  (assert-violations "cond => test and receiver are still walked" '(h k) violations))

(let ((violations (check-source
                   "(define (f x) (cond ((p x) (g x) (h x))))"
                   '(p))))
  (assert-violations "cond three-expression clause walks every expression" '(g h) violations))

(let ((violations (check-source
                   "(define (f x) (cond (x 1 => 2)))"
                   '())))
  (assert-violations "cond => outside the second position is flagged" '(=>) violations))

(let ((violations (check-source
                   "(define (f x) (cond ((g x) else)))"
                   '())))
  (assert-violations "cond else outside the head is flagged" '(else g) violations))

(display "Test group: guard") (newline)

(let ((violations (check-source
                   "(guard (exn ((string? exn) (display exn))) (error \"oops\"))"
                   '(string? display error))))
  (assert-violations-empty "guard binds exception variable" violations))

(let ((violations (check-source
                   "(guard (exn ((message-condition? exn) (condition-message exn)) (else (display \"unknown\"))) (risky-operation))"
                   '(message-condition? condition-message display risky-operation))))
  (assert-violations-empty "guard with else clause" violations))

(let ((violations (check-source
                   "(guard (e ((pair? e) (car e))) (error \"fail\"))"
                   '(pair? car error))))
  (assert-violations-empty "guard simple" violations))

(let ((violations (check-source
                   "(guard (e ((assq 'a e) => cdr)) (raise 1))"
                   '(assq cdr raise))))
  (assert-violations-empty "guard => is not an identifier" violations))

;; --- Test: a binding named after a keyword ---
(display "Test group: shadowed keyword") (newline)

;; HC-58: binding a keyword is rejected, because the walker would read a
;; call through that binding as the keyword and skip or misread its operands
(let ((violations (check-source
                   "(define (f quote) (quote system)) (f (lambda (p) (p \"true\")))"
                   '())))
  (assert-violations "shadowed quote is rejected" '(quote) violations))

(let ((violations (check-source "(define (f quote) 'system)" '())))
  (assert-violations "shadowed quote via reader abbreviation" '(quote) violations))

(let ((violations (check-source "(define (f cond) (cond system))" '())))
  (assert-violations "shadowed cond is rejected" '(cond) violations))

(let ((violations (check-source "(define (f case) (case 1 system))" '(case))))
  (assert-violations "shadowed case is rejected though case is whitelisted" '(case) violations)
  (assert-equal "shadowed keyword context" '(shadows-keyword)
                (map wl-violation-context violations)))

(let ((violations (check-source "(begin (define quote (lambda (x) x))) ((quote system) \"x\")" '())))
  (assert-violations "quote defined inside begin is rejected" '(quote) violations))

(let ((violations (check-source "(define (f) (begin (define cond (lambda a a))) (cond system))" '())))
  (assert-violations "cond defined inside an internal begin is rejected" '(cond) violations))

(let ((violations (check-source "(define (f x) (quote system))" '())))
  (assert-violations-empty "unshadowed quote is still skipped" violations))

;; One test per binder the walker knows
(let ((violations (check-source "(define (quote) 1)" '())))
  (assert-violations "define-fn name" '(quote) violations))

(let ((violations (check-source "(define (f =>) 1)" '())))
  (assert-violations "define-fn parameter" '(=>) violations))

(let ((violations (check-source "(define else 1)" '())))
  (assert-violations "define-var with a value" '(else) violations))

(let ((violations (check-source "(define quote)" '())))
  (assert-violations "define-var without a value" '(quote) violations))

(let ((violations (check-source "(lambda (quote) 1)" '())))
  (assert-violations "lambda parameter" '(quote) violations))

(let ((violations (check-source "(let quote ((x 1)) x)" '())))
  (assert-violations "named let name" '(quote) violations))

(let ((violations (check-source "(let ((lambda 1)) 1)" '())))
  (assert-violations "let variable" '(lambda) violations))

(let ((violations (check-source "(letrec ((quote 1)) 1)" '())))
  (assert-violations "letrec variable" '(quote) violations))

(let ((violations (check-source "(let* ((quote 1)) 1)" '())))
  (assert-violations "let* variable" '(quote) violations))

(let ((violations (check-source "(case-lambda ((quote) 1))" '())))
  (assert-violations "case-lambda parameter" '(quote) violations))

(let ((violations (check-source "(do ((quote 1)) (#t 1))" '())))
  (assert-violations "do variable" '(quote) violations))

(let ((violations (check-source "(let-values (((quote) (values 1))) 1)" '(values))))
  (assert-violations "let-values variable" '(quote) violations))

(let ((violations (check-source "(guard (quote (#t 1)) 1)" '())))
  (assert-violations "guard variable" '(quote) violations))

(let ((violations (check-source "(define (f) (define (g) 1) (g))" '())))
  (assert-violations-empty "ordinary names are not keywords" violations))

;; Every keyword the walker gives meaning to is rejected as a binding
(for-each
 (lambda (kw)
   (let ((violations (check-expressions (list (list 'lambda (list kw) 1)) '())))
     (assert-violations (string-append "binding " (symbol->string kw) " is rejected")
                        (list kw) violations)))
 '(define lambda let letrec letrec* let* case-lambda do let-values
   case guard parameterize set! quote begin if cond when unless and
   or define-syntax syntax-case syntax-rules else =>
   quasiquote unquote unquote-splicing))

;; HC-85: Chez syntax the walker does not know, bound and then called,
;; is a plain call. main.ss stops on the syntax only when it is unbound.
(for-each
 (lambda (kw)
   (let ((violations (check-expressions (list (list 'lambda (list kw) (list kw 1))) '())))
     (assert-violations-empty (string-append "binding and calling " (symbol->string kw) " is accepted")
                              violations)))
 '(let*-values define-record-type assert time datum prefix parent predicate fields _))

;; HC-134: the syntax pass does not read inside Chez syntax it has no meaning
;; for, so the walker must report such a form without raising on what is in it.
(assert-equal "a dotted pair in a template is walked, not raised on"
              '(system - + quasiquote)
              (collect-unbound (read-all-expressions "(define ops `((+ . 1) (- . system)))")))
(for-each
 (lambda (source)
   (assert-equal (string-append "the walker reports " source)
                 '(#t #t)
                 (let ((unbound (collect-unbound
                                 (read-all-expressions (string-append "(let-syntax () " source ")")))))
                   (list (and (memq 'let-syntax unbound) #t)
                         (and (memq 'system unbound) #t)))))
 '("(f . system)" "(define . system)" "(begin 1 . system)" "(f (1 . (2 . system)))"
   "(let* ((x 1) . system) 1)" "(let* ((x . system)) 1)"
   "(let-values (((a) 1) . system) 1)" "(let-values (((a) 1 . system)) 1)"
   "(parameterize ((p 1) . system) 1)" "(parameterize ((p . system)) 1)"
   "(case 1 ((1) 2) . system)" "(case 1 ((1) . system))"
   "(cond (1 2) . system)" "(cond (1 . system))" "(cond (else . system))"
   "(guard (e (1 . system)) 1)" "(guard (e . system) 1)" "(guard ((e) (system)) 1)" "(guard system 1)"
   "(do ((i 0)) (1 . system))" "(do ((i 0 . system)) (1))"
   "(case-lambda ((a) . system))" "(case-lambda ((a) 1) . system)"))

;; Chez runs every unquote in a template. The passes find the code only in a
;; plain list, so anywhere else it is reported even with quasiquote allowed.
(define (unread-template? source)
  (exists (lambda (v) (eq? (wl-violation-context v) 'unquote-outside-plain-list))
          (check-source source '(quasiquote unquote unquote-splicing list a x f assert))))
(for-each
 (lambda (source) (assert-equal (string-append "unread code in a template: " source) #t (unread-template? source)))
 '("`#(,x)" "`#(a ,@x)" "`(a #(b (,x)))" "`#&,x" "`(a . #(,x))" "(define (g) (list `(#(,x))))"
   "`(,x . 1)" "`(,@x . 1)" "`((,x) . 1)" "`(1 (2 . (,x . 3)))"
   "`(quote ,x)" "`(() (quote ,x))" "`(1 (quote (2 ,x)))" "`(if ,x 1 2)" "`(1 (cond (,x 1)))"
   "`((let ((x 1)) ,x) ())" "`(case-lambda (1 ,x) ())" "`(else ,x)" "`(let*-values () ,x)"
   "`(define-record-type ,x)" "`(assert ,x)" "`(1 `(2 ,x))" "`(1 ,(f `(quote ,x)))"
   "`(a . ,x)" "`(1 (a . ,x))" "`(1 unquote x x)" "`(1 (unquote x x))" "`(1 (unquote))" "`((quote ,x) . ,x)" "`(1 unquote-splicing x)"
   "`,@x" "`,@#(,x)" "`,@(quote ,x)" "`,@(1 . 2)" "(define (g) (list `,@#(,x)))"
   ;; HC-146: the symbol quasiquote after the head, where the tail may read as a nested template
   "`(1 quasiquote ,x 3)" "`(1 quasiquote ,x)" "`(1 . `,x)" "`(1 quasiquote 2 ,x)" "`(1 quasiquote (2 ,x) 3)"
   "`(1 quasiquote ,@x 3)" "`(1 (a quasiquote ,x 3))" "`(1 . `(2 ,x))" "`(,x quasiquote ,x 3)"
   ;; HC-147: the symbol quote after the head, where the tail reads as quoted data
   "`(1 quote ,x 3)" "`(1 quote ,x)" "`(1 . ',x)" "`(1 quote 2 ,x)" "`(1 quote (2 ,x) 3)"
   "`(1 quote ,@x 3)" "`(1 (a quote ,x 3))" "`(1 . '(2 ,x))" "`(,x quote ,x 3)"))
(for-each
 (lambda (source) (assert-equal (string-append "no unread code in a template: " source) #f (unread-template? source)))
 '("`#(a)" "`(,x #(a))" "(f '#(,x))" "`(,x (1 . 2))"
   "`,x" "`(,x)" "`(a ,x ,@x)" "`(1 (a ,x) () \"s\")" "`(1 (quote x) (if . 1) ,x)" "`(,x . ,x)" "`(1 . ,x)"
   "`(1 ,(if x `(2 ,x) (quote x)))"
   "`(1 quasiquote 3)" "`(,x quasiquote 3)" "`(,x . `(2 3))" "`(1 quasiquote)"
   "`(1 quote 3)" "`(,x quote 3)" "`(,x . '(2 3))" "`(1 quote)" "`(1 '3 ,x)"))

;; Such a form with nothing dotted in it is still read by its grammar.
(assert-equal "a well-formed cond in a macro form is walked as a cond"
              '(system let-syntax)
              (collect-unbound (read-all-expressions "(let-syntax () (cond (else (system))))")))

;; Only a symbol can be syntax; a violation id need not be one.
(assert-equal "a number is not Chez syntax" #f (chez-syntax? 1))
(assert-equal "a string naming a keyword is not Chez syntax" #f (chez-syntax? "let"))

(let ((violations (check-source "(define (f list) (list 1))" '())))
  (assert-violations-empty "binding a procedure name is not shadowing" violations))

(assert-equal "collect-unbound still returns the unbound identifiers"
              '(g)
              (collect-unbound (read-all-expressions "(define (f quote) (g quote))")))

;; --- Test: internal define mutual visibility ---
(display "Test group: internal define mutual visibility") (newline)

(let ((violations (check-source
                   "(define (outer x) (define (f n) (if (= n 0) 1 (g (- n 1)))) (define (g n) (if (= n 0) 1 (f (- n 1)))) (f x))"
                   '(= -))))
  (assert-violations-empty "internal defines are mutually visible" violations))

;; --- Test group: lambda internal define mutual visibility ---
(display "Test group: lambda internal define mutual visibility") (newline)

;; Internal defines inside a lambda body should be mutually visible
(let ((violations (check-source
                   "(lambda (x) (define (f n) (if (= n 0) 1 (g (- n 1)))) (define (g n) (if (= n 0) 1 (f (- n 1)))) (f x))"
                   '(= -))))
  (assert-violations-empty "lambda internal defines are mutually visible" violations))

;; --- Test group: case-lambda internal define mutual visibility ---
(display "Test group: case-lambda internal define mutual visibility") (newline)

;; Internal defines inside a case-lambda clause should be mutually visible
(let ((violations (check-source
                   "(case-lambda ((x) (define (f n) (if (= n 0) 1 (g (- n 1)))) (define (g n) (if (= n 0) 1 (f (- n 1)))) (f x)))"
                   '(= -))))
  (assert-violations-empty "case-lambda internal defines are mutually visible" violations))

;; --- Test: a call through a rebound keyword ---
(display "Test group: call through a rebound keyword") (newline)

;; HC-79: once a keyword is bound, (let begin-unsafe (let ((e 1)) e)) is a
;; call that Chez accepts, so the syntax pass lets it through. The walker
;; must still reject the program rather than raise while destructuring it
;; as a named let.

;; (identifier . context) per violation, or (crashed . message)
(define (violations-of source)
  (guard (e (#t (list (cons 'crashed (if (message-condition? e)
                                         (condition-message e)
                                         e)))))
    (map (lambda (v) (cons (wl-violation-identifier v) (wl-violation-context v)))
         (check-source source '()))))

(define (assert-shadows test-name keyword source)
  (let ((found (violations-of source)))
    (assert-equal test-name
                  (list keyword 'shadows-keyword)
                  (if (member (cons keyword 'shadows-keyword) found)
                      (list keyword 'shadows-keyword)
                      found))))

(assert-shadows "let parameter, then let called as a named let" 'let
                "(define (f let) (let begin-unsafe (let ((e 1)) e)))")
(assert-shadows "top-level define of let, then let called" 'let
                "(define let 1) (let begin-unsafe (let ((e 1)) e))")
(assert-shadows "let defined in a library body, then called" 'let
                "(library (m) (export) (import (rnrs)) (define let 1) (let begin-unsafe (let ((e 1)) e)))")
(assert-shadows "let defined in a top-level begin, then called" 'let
                "(begin (define let 1)) (let begin-unsafe (let ((e 1)) e))")

;; A form one operand longer than the keyword allows is a call, so its
;; would-be binding names are free references
(let ((violations (check-source "(define (f let) (let ((x 1 2)) 3))" '())))
  (assert-violations "let call with a three-element binding" '(let x) violations))
(let ((violations (check-source "(define (f let) (let loop ((x 1 2)) 3))" '())))
  (assert-violations "named let call with a three-element binding" '(let loop x) violations))
(let ((violations (check-source "(define (f letrec) (letrec ((x 1 2)) 3))" '())))
  (assert-violations "letrec call with a three-element binding" '(letrec x) violations))
(let ((violations (check-source "(define (f do) (do ((x 1 2 3)) (4)))" '())))
  (assert-violations "do call with a four-element binding" '(do x) violations))

;; Every keyword, called through a parameter of that name with operands
;; Chez reads as expressions but the keyword's own grammar would not accept
(for-each
 (lambda (keyword)
   (for-each
    (lambda (operands)
      (let ((name (symbol->string keyword)))
        (assert-shadows (string-append "(" name " " operands ") through a binding")
                        keyword
                        (string-append "(define (f " name ") (" name " " operands "))"))))
    '("1" "1 2" "(1) 2" "(x) 2" "(x 1 2) 3" "x (1) 2" "x (y) 2"
      "((x)) (y) 2" "x ((y 1 2 3)) 2" "(1 2) (3) 4")))
 '(define lambda let letrec letrec* let* case-lambda do let-values
   case guard parameterize set! quote begin if cond when unless and
   or define-syntax syntax-case syntax-rules else =>))

;; --- Test group: use before a top-level definition (HC-121) ---
(display "Test group: use before a top-level definition") (newline)

;; Chez evaluates a program form by form, so a name used before the form that
;; defines it still has its outer meaning. system is a Chez procedure; helper
;; is no name of Chez's.
(define safe '(display + - apply list string-contains))

(define (assert-found test-name expected source)
  (assert-equal test-name expected
                (map (lambda (v) (cons (wl-violation-identifier v) (wl-violation-context v)))
                     (check-source source safe))))

(define early-system '((system . used-before-definition)))

(assert-found "a forbidden call before the define" early-system
              "(system \"ls\") (define (system x) x)")
(assert-found "the same call after the define" '()
              "(define (system x) x) (system \"ls\")")
(assert-found "a call inside an earlier procedure" early-system
              "(define (f) (system \"ls\")) (define (system x) x) (f)")
(assert-found "a call inside an earlier lambda" early-system
              "(define f (lambda () (system \"ls\"))) (define (system x) x) (f)")
(assert-found "a call inside an earlier case-lambda" early-system
              "(define f (case-lambda (() (system \"ls\")))) (define (system x) x) (f)")
(assert-found "an assignment before the define" early-system
              "(set! system 1) (define (system x) x)")
(assert-found "a call earlier in the same begin" early-system
              "(begin (system \"ls\") (define (system x) x))")
(assert-found "a call before a begin that defines the name" early-system
              "(system \"ls\") (begin (define (system x) x))")
(assert-found "a call before a begin inside a begin that defines the name" early-system
              "(system \"ls\") (begin (begin (define (system x) x)))")
(assert-found "a call in a begin before the define" early-system
              "(begin (system \"ls\")) (define (system x) x)")
(assert-found "a procedure in a begin before the define" early-system
              "(begin (define (f) (system \"ls\")) (f)) (define (system x) x)")
(assert-found "Chez syntax before the define" '((time . used-before-definition))
              "(time (+ 1 2)) (define (time x) x)")
(assert-found "a definition's own name is the program's" '()
              "(define (system x) (if x (system 1) x))")
(assert-found "a parameter hides the later definition" '()
              "(define (f system) (system 1)) (define (system x) x)")

;; An allowlisted name too: every other pass reads the later definition, so
;; this loop through the real apply was accepted.
(assert-found "an allowlisted name before the define" '((apply . used-before-definition))
              "(define (f) (apply f '())) (f) (define (apply g l) 0)")
(assert-found "an allowlisted name Chez lacks, before the define" '((string-contains . used-before-definition))
              "(define (f) (string-contains \"a\" \"b\")) (define (string-contains a b) 0)")
(assert-found "an allowlisted name after the define" '()
              "(define (list . x) x) (list 1)")

;; A name only the program has may be used by an earlier procedure, but no
;; earlier form may use it directly.
(assert-found "mutual recursion between top-level definitions" '()
              "(define (f n) (g n)) (define (g n) (f n))")
(assert-found "a later name inside a lambda" '()
              "(define f (lambda () (helper))) (define (helper) 1) (f)")
(assert-found "a later name inside a case-lambda" '()
              "(define f (case-lambda (() (helper)))) (define (helper) 1) (f)")
(assert-found "a later name from inside a begin" '()
              "(begin (define (f) (helper))) (define (helper) 1)")
(assert-found "a later name used directly" '((helper . used-before-definition))
              "(helper) (define (helper) 1)")
(assert-found "a later name in the value of a definition" '((helper . used-before-definition))
              "(define x (helper)) (define (helper) 1)")
(assert-found "a name defined in an earlier begin stays in that begin" '((helper . unbound))
              "(begin (define (helper) 1)) (helper)")
(assert-found "a name defined in a later begin stays in that begin" '((helper . used-before-definition))
              "(define (f) (helper)) (begin (define (helper) 1))")

;; Definitions in a body are one scope, so their order does not matter.
(assert-found "a name defined later in a body is the program's" '()
              "(define (f) (define (g) (system 1)) (define (system x) x) (g))")

;; A form that reaches names or code outside the program may not be rebound,
;; as #%name reads as ($primitive name) and import can bring in anything.
(for-each
 (lambda (keyword)
   (let ((name (symbol->string keyword)))
     (assert-found (string-append "defining " name) (list (cons keyword 'shadows-keyword))
                   (string-append "(define (" name " x) x)"))
     (assert-found (string-append "a parameter named " name) (list (cons keyword 'shadows-keyword))
                   (string-append "(define (f " name ") 1)"))))
 '($primitive $system import import-only library top-level-program module
   include alias eval-when meta-cond define-property let-syntax letrec-syntax
   fluid-let-syntax foreign-procedure foreign-callable))

;; --- Test group: set! on a name from outside the program (HC-123) ---
(display "Test group: set! on a name from outside the program") (newline)

;; Every other pass reads string-contains as the harness's procedure, so this
;; loop through the assigned one was accepted. Chez refuses to assign its own
;; names, but the harness's string-contains and tools are ordinary variables.
(define assigned '((string-contains . assigned-not-defined)))

(assert-found "an assignment to a name the harness supplies" assigned
              "(define (f n) (string-contains n n)) (define (h n m) (f n)) (set! string-contains h) (f \"a\")")
(assert-found "an assignment inside a procedure" assigned
              "(define (f) (set! string-contains f)) (f)")
(assert-found "the same name assigned and called" assigned
              "(set! string-contains 1) (string-contains \"a\" \"b\") (set! string-contains 2)")
(assert-found "an assignment to one of Chez's allowlisted names" '((list . assigned-not-defined))
              "(set! list 1)")
(assert-found "an assignment beside a local variable of that name" assigned
              "(define (f string-contains) string-contains) (set! string-contains 1)")
(assert-found "an assignment to a name off the allowlist" '((system . unbound))
              "(set! system 1)")
(assert-found "an assignment before the program's own definition"
              '((string-contains . used-before-definition))
              "(set! string-contains 1) (define (string-contains a b) 0)")
(assert-found "the value of an assignment is still checked"
              '((string-contains . assigned-not-defined) (system . unbound))
              "(set! string-contains system)")
(assert-found "an assignment to the program's own definition of the name" '()
              "(define (string-contains a b) 0) (set! string-contains list)")
(assert-found "an assignment to a parameter of that name" '()
              "(define (f string-contains) (set! string-contains 1) string-contains)")
(assert-found "an assignment to a let variable of that name" '()
              "(let ((string-contains 0)) (set! string-contains 1))")

;; --- Test group: a definition outside a body (HC-123) ---
(display "Test group: a definition outside a body") (newline)

;; Chez expands (and X), (or X) and an else clause to X itself, so a define
;; there rebinds the name for the forms around it. No pass looks for one, so
;; each still read list as Chez's own.
(for-each
 (lambda (body)
   (assert-found (string-append "a definition in " body) '((list . misplaced-definition)) body)
   (assert-found (string-append "in a procedure, a definition in " body)
                 '((list . misplaced-definition))
                 (string-append "(define (f l) " body " (list l))")))
 '("(and (define (list x) x))"
   "(or (define list 1))"
   "(cond (else (define (list x) x)))"
   "(case 1 (else (define (list x) x) 1))"
   "(guard (e (else (define (list x) x))) 1)"
   "(and (begin (define (list x) x)))"
   "(begin (and (and (define list 1))))"
   "(if #t (define list 1))"
   "(+ 1 (define list 1))"))
(assert-found "an assignment inside a misplaced definition" '((format . misplaced-definition))
              "(and (define format (begin (set! format 1))))")
(assert-found "a misplaced definition that names no symbol" '((define . misplaced-definition))
              "(and (define ((f x) y) 1))")
;; Every body may hold a definition.
(for-each
 (lambda (source)
   (assert-found (string-append "a definition in the body of " source) '() source))
 '("(lambda () (define y 1) y)"
   "(case-lambda (() (define y 1) y))"
   "(let () (define y 1) y)"
   "(let ((a 1)) (define y 1) y)"
   "(let g ((a 1)) (define y 1) y)"
   "(let* ((a 1)) (define y 1) y)"
   "(letrec ((a 1)) (define y 1) y)"
   "(let-values (((a) 1)) (define y 1) y)"
   "(parameterize () (define y 1) y)"
   "(guard (e (#t 1)) (define y 1) y)"
   "(guard (e (#t 0)) (define max 0) (set! max 1) max)"
   "(define (f) (begin (define y 1) y))"
   "(define (f) (begin (begin (define y 1) y)))"
   "(begin (define y 1) y)"
   "(begin (begin (define y 1) y))"))

;; A guard's clauses are outside its body.
(assert-found "a guard clause does not see the body's definitions" '((y . unbound))
              "(guard (e (#t y)) (define y 1) y)")

;; --- Summary ---
(newline)
(display "Results: ")
(display pass-count) (display " passed, ")
(display fail-count) (display " failed") (newline)

(when (> fail-count 0)
  (exit 1))
