;; test-cyclic-vector.ss
;; Tests for the rule that no vector may hold itself (HC-115, HC-116):
;; display and format never finish on one.
;;
;; Run with: scheme --libdirs ../src --program test-cyclic-vector.ss

(import (rnrs)
        (harness-checker termination)
        (harness-checker whitelist-checker))

(define pass-count 0)
(define fail-count 0)

(define (assert-kinds name expected source)
  (let ((kinds (map termination-violation-kind
                    (check-termination (read-all-expressions source) '()))))
    (if (equal? expected kinds)
        (set! pass-count (+ pass-count 1))
        (begin
          (set! fail-count (+ fail-count 1))
          (display "  FAIL: ") (write kinds) (display " for ") (display name) (newline)))))

(define (rejected source) (assert-kinds source '(cyclic-vector) source))
(define (accepted source) (assert-kinds source '() source))

;; Each of these builds a vector that holds itself.
(for-each rejected
  '("(define v (make-vector 1 0)) (vector-set! v 0 v) (display v)"
    "(define v (make-vector 1 0)) (vector-set! v 0 v) (format \"~a\" v)"
    ;; No printer in sight: a harness may print the result.
    "(define v (make-vector 1 0)) (vector-set! v 0 v) v"
    "(define v (make-vector 1 0)) (vector-fill! v v)"
    ;; Through a pair, a second vector, a copy or a quasiquote.
    "(define v (make-vector 1 0)) (vector-set! v 0 (list 1 v))"
    "(define v (make-vector 1 0)) (vector-set! v 0 (cons v 1))"
    "(define v (vector 0)) (define w (vector v)) (vector-set! v 0 w)"
    "(define v (vector 0)) (vector-set! v 0 (list->vector (list v)))"
    "(define v (vector 0)) (vector-set! v 0 (append (list 1) (list v)))"
    "(define v (vector 0)) (vector-set! v 0 `(a (b ,v)))"
    "(define v (vector 0)) (vector-set! v 0 (map (lambda (x) v) '(1 2)))"
    "(define v (vector 0)) (vector-set! v 0 (vector->list (vector v)))"
    ;; Every way to make a vector.
    "(define v (vector 0)) (vector-set! v 0 v)"
    "(define v '#(0)) (vector-set! v 0 v)"
    "(define v #(0)) (vector-set! v 0 v)"
    "(define v (list->vector '(0))) (vector-set! v 0 v)"
    "(define v (list->vector (string->list \"ab\"))) (vector-set! v 0 v)"
    "(define v (vector-map (lambda (x) x) (vector 1))) (vector-set! v 0 v)"
    "(define v (car '(#(0) #(1)))) (vector-set! v 0 v)"
    "(define v (car (cdr (car '((1 #(0))))))) (vector-set! v 0 v)"
    "(define v (car `(#(0) 1))) (vector-set! v 0 v)"
    "(define v (car `(1 . #(0)))) (define w (cdr `(1 . #(0)))) (vector-set! w 0 w)"
    "(define v (vector-ref '#(#(0)) 0)) (vector-set! v 0 v)"
    ;; Through variables, calls and higher-order built-ins.
    "(define v (vector 0)) (define w v) (vector-set! w 0 v)"
    "(define (put! v x) (vector-set! v 0 x)) (define v (vector 0)) (put! v v)"
    "(define (id x) x) (define v (vector 0)) (vector-set! v 0 (id v))"
    "(define v (vector 0)) (define (get) v) (vector-set! v 0 (get))"
    "(define v (vector 0)) (define x 1) (set! x v) (vector-set! v 0 x)"
    "(define v (vector 0)) (for-each (lambda (x) (vector-set! v 0 x)) (list 1 v))"
    "(define v (vector 0)) (for-each vector-set! (list v) '(0) (list v))"
    "(define v (vector 0)) (apply vector-set! (list v 0 v))"
    "(define v (vector 0)) (apply vector-fill! v (list v))"
    "(define (f x) (vector-set! (car x) 0 (car x))) (apply f '((#(0))))"
    "(define v (vector 0)) (define (f x) (vector-set! v 0 (car x))) (apply f `((,v)))"
    "(define (f x) (vector-set! (car x) 0 (car x))) (map f '((#(0))))"
    "(define v (vector 0)) (define s vector-set!) (s v 0 v)"
    "(define v (vector 0)) (call-with-values (lambda () (values v 0 v)) vector-set!)"
    "(define v (vector 0)) (let-values (((a b) (values v v))) (vector-set! a 0 b))"
    ;; Several lists deep, through every compound accessor.
    "(define v (vector 0)) (define l (list (list v))) (vector-set! (caar l) 0 v)"
    "(define v (vector 0)) (define l (list (list v))) (vector-set! v 0 (caar l))"
    "(define v (vector 0)) (define l (list 1 v)) (vector-set! (cadr l) 0 v)"
    "(define l '((a #(0)))) (vector-set! (cadar l) 0 l)"
    "(define l (list 1 (list (vector 0)))) (vector-set! (caadr l) 0 (caadr l))"
    "(define l (list (cons 1 (vector 0)))) (vector-set! (cdar l) 0 (cdar l))"
    "(define l (cons 1 (cons 1 (vector 0)))) (vector-set! (cddr l) 0 (cddr l))"
    "(define v (vector 0)) (define l (list (list (list v)))) (vector-set! (caaar l) 0 v)"
    "(define v (vector 0)) (define l (list (list 1 (list v)))) (vector-set! (car (cadar l)) 0 v)"
    "(define v (vector 0)) (define l (list 1 2 v)) (vector-set! (caddr l) 0 v)"
    "(define l (list 1 (list 1 2) (cons 1 (vector 0)))) (vector-set! (cdr (caddr l)) 0 l)"
    "(define l (list (cons 1 (cons 2 (vector 0))))) (vector-set! (cddar l) 0 l)"
    "(define l (list 1 (cons (cons 2 3) (vector 0)))) (vector-set! (cdadr l) 0 l)"
    "(define l (list (list (cons 1 (vector 0))))) (vector-set! (cdaar l) 0 l)"
    "(define l (cons 1 (cons 2 (cons 3 (vector 0))))) (vector-set! (cdddr l) 0 l)"
    "(define v (vector 0)) (define m (map caar (list (list (list v))))) (vector-set! (car m) 0 v)"
    "(define v (vector 0)) (let-values ((r (values (list v)))) (vector-set! (caar r) 0 v))"
    "(define v (vector 0)) (let-values ((r (values v 1))) (vector-set! v 0 (car r)))"
    "(define v (vector 0)) (let-values (((a . r) (values 1 v))) (vector-set! v 0 (car r)))"
    "(define v (vector 0)) (let-values (((a . r) (values 1 v))) (vector-set! (car r) 0 (car r)))"
    "(define v (vector 0)) (let*-values (((a . r) (values 1 v)) ((b) (car r))) (vector-set! b 0 v))"
    "(define v (vector 0)) (let-values (((a . r) (values 1 v))) (for-each (lambda (x) (vector-set! v 0 x)) r))"
    "(define v (vector 0)) (vector-for-each (lambda (x) (vector-set! x 0 v)) (vector v))"
    "(define v (vector 0)) (define w (fold-left (lambda (a x) a) v '(1))) (vector-set! v 0 w)"
    ;; Data from outside the program: arguments may be one object.
    "(define (f v) (vector-set! v 0 v))"
    "(define (f v w) (vector-set! v 0 w))"
    "(define (f . r) (vector-set! (car r) 0 r))"
    "(define r (get-rows \"x\")) (vector-set! r 0 r)"
    "(define r (get-rows '(1))) (vector-set! (car r) 0 r)"
    "(define v (vector 0)) (define r (echo v)) (vector-set! v 0 r)"
    "(define v (vector 0)) (define r (echo (list v car))) (vector-set! v 0 r)"))

;; The two-store cycle is reported at both stores.
(assert-kinds "both stores of a two-vector cycle" '(cyclic-vector cyclic-vector)
  "(define v (vector 0)) (define w (vector 0)) (vector-set! v 0 w) (vector-set! w 0 v)")
(assert-kinds "a tool that gets vector-set! may store anything"
  '(unresolved-call cyclic-vector)
  "(define v (vector 0)) ((run-with vector-set! v))")

;; None of these can.
(for-each accepted
  '("(define v (make-vector 3 0)) (vector-set! v 0 1) (display v)"
    "(define v (make-vector 3 0)) (vector-fill! v \"x\")"
    ;; Swap two elements, in a vector and in a row.
    "(define v (vector 1 2)) (define t (vector-ref v 0)) (vector-set! v 0 (vector-ref v 1)) (vector-set! v 1 t)"
    "(define g (vector (vector 1 2) (vector 3 4))) (define r (vector-ref g 0)) (vector-set! r 0 (vector-ref r 1))"
    "(define g '#(#(1 2) #(3 4))) (define r (vector-ref g 0)) (vector-set! r 0 (vector-ref r 1)) (vector-set! g 0 (vector-ref g 1))"
    "(define rows (list (vector 1 2) (vector 3 4))) (for-each (lambda (r) (vector-set! r 0 (vector-ref r 1))) rows) (display rows)"
    "(define rows (list (vector 1 2))) (vector-set! (car rows) 0 (vector->list (car rows)))"
    "(define rows (list (list 1 (vector 1 2)))) (vector-set! (cadar rows) 0 (vector-ref (cadar rows) 1)) (display rows)"
    "(define rows `(#(1 2) 3)) (vector-set! (car rows) 0 (vector-ref (car rows) 1))"
    "(define rows (list (vector 1 2))) (vector-set! (car rows) 0 (list 1 2))"
    ;; A grid built row by row; two makers that look alike are two vectors.
    "(define g (make-vector 3 0)) (define (row) (make-vector 3 0)) (vector-set! g 0 (row))"
    "(define v (make-vector 3 0)) (define w (make-vector 3 0)) (vector-set! v 0 w)"
    ;; Buckets: an element grows by a cons onto itself.
    "(define b (make-vector 3 '())) (vector-set! b 0 (cons 1 (vector-ref b 0))) (display b)"
    ;; A copy is a new object.
    "(define v (vector 1 2)) (define w (list->vector (vector->list v))) (vector-set! v 0 w)"
    "(define v (vector 1 2)) (define l (vector->list v)) (vector-set! v 0 l)"
    ;; A number computed from the vector is not the vector.
    "(define v (vector 1 2)) (vector-set! v 0 (vector-length v))"
    "(define v (vector 0)) (vector-set! v 0 (map (lambda (x) (vector-ref v 0)) '(1)))"
    "(define v (vector 0)) (vector-set! v 0 (get-rows \"x\"))"
    "(define v (vector 0)) (vector-set! v 0 (get-rows (get-name \"x\")))"
    ;; An unseen caller's data goes into the program's own vector.
    "(define (f l) (let ((v (make-vector 3 0))) (vector-set! v 0 l) (vector-set! v 1 (car l)) v))"
    "(define (f v) (vector-set! v 0 1))"))

;; A vector the control-flow analysis used to lose, with a procedure in it.
(for-each
  (lambda (make)
    (assert-kinds (string-append "recursion through " make) '(no-decreasing-arg)
      (string-append "(define v " make ") (define (f) ((vector-ref v 0)))"
                     " (vector-set! v 0 f) (f)")))
  '("(make-vector 1 0)" "'#(0)" "#(0)" "(list->vector '(0))" "(car '(#(0)))"
    "(get-rows \"x\")"))
(assert-kinds "recursion through an unseen caller's vector" '(no-decreasing-arg)
  "(define (g v) (vector-set! v 0 g) ((vector-ref v 0) v))")

;; The same through the rest name of let-values, or several lists deep.
(for-each
  (lambda (source) (assert-kinds source '(no-decreasing-arg) source))
  '("(define (f) (let-values (((a . r) (values 1 f))) ((car r)))) (f)"
    "(define (f) ((cadar (list (list 1 f))))) (f)"
    "(define (f) ((vector-ref (cadar (list (list 1 (vector f)))) 0))) (f)"
    "(define l (list (list (vector 0)))) (define (f) ((car (vector->list (caar l))))) (vector-set! (car (car l)) 0 f) (f)"
    "(define v (vector 0)) (define (f) (let-values (((a . r) (values 1 v))) ((vector-ref (car r) 0)))) (vector-set! v 0 f) (f)"
    "(define v (vector 0)) (define (f) (let-values ((r (values v))) ((vector-ref (car r) 0)))) (vector-set! v 0 f) (f)"
    "(define v (vector 0)) (define (f) (let-values (((a . r) (values 1 v))) (for-each (lambda (w) ((vector-ref w 0))) r))) (vector-set! v 0 f) (f)"
    "(define (f) (let-values (((a . r) (values 1 (vector f)))) ((vector-ref (car r) 0)))) (f)"
    "(define q `(#(0) 1)) (define (f) ((vector-ref (car q) 0))) (vector-set! (car q) 0 f) (f)"))

(newline)
(display "Passed: ") (display pass-count) (newline)
(display "Failed: ") (display fail-count) (newline)
(when (> fail-count 0) (exit 1))
