;; test-exactness.ss
;; Tests for the exactness pass: a numeric loop must count on exact numbers.
;;
;; Run with: scheme --libdirs ../src --program test-exactness.ss

(import (rnrs)
        (only (chezscheme) format)
        (harness-checker termination)
        (harness-checker whitelist-checker))

(define pass-count 0)
(define fail-count 0)

(define (assert-true name value)
  (if value
      (set! pass-count (+ pass-count 1))
      (begin
        (set! fail-count (+ fail-count 1))
        (display "  FAIL: ") (display name) (newline))))

(define (check source)
  (check-termination (read-all-expressions source) '()))

(define (contains? str part)
  (let ((n (string-length str)) (k (string-length part)))
    (let loop ((i 0))
      (and (<= (+ i k) n)
           (or (string=? (substring str i (+ i k)) part) (loop (+ i 1)))))))
(define (assert-float-rejected name source)
  (let ((violations (check source)))
    (assert-true (string-append name ": rejected") (pair? violations))
    (assert-true (string-append name ": says float")
      (exists (lambda (v) (contains? (termination-violation-reason v) "may be a float"))
              violations))))
(define (assert-exact-accepted name source)
  (assert-true (string-append name ": accepted") (null? (check source))))
(define f "(define (f n) (if (<= n 0) 0 (f (- n 1))))")
(define up "(define (f n) (let loop ((i 0)) (if (>= i n) 0 (loop (+ i 1)))))")
(define (f-on arg) (string-append f " (display (f " arg "))"))
(define (up-to arg) (string-append up " (display (f " arg "))"))

;; A procedure nothing calls takes whatever its harness passes.
(assert-float-rejected "uncalled countdown" f)
(assert-float-rejected "uncalled count up" up)
(assert-float-rejected "uncalled = stop" "(define (f n) (let loop ((i 0)) (if (= i n) 0 (loop (+ i 1)))))")
(assert-float-rejected "uncalled mutual countdown"
  "(define (ev n) (if (<= n 0) #t (od (- n 1)))) (define (od n) (if (<= n 0) #f (ev (- n 1))))")
(assert-float-rejected "rest formal of an uncalled procedure"
  "(define (f . r) (let loop ((i (car r))) (if (<= i 0) 0 (loop (- i 1)))))")
(assert-exact-accepted "uncalled, but only its helper counts"
  "(define (f l) (up (length l))) (define (up n) (let loop ((i 0)) (if (>= i n) 0 (loop (+ i 1)))))")
(assert-exact-accepted "helper inside an uncalled procedure"
  "(define (g l) (define (down n) (if (<= n 0) 0 (down (- n 1)))) (down (length l)))")
(assert-float-rejected "helper given an uncalled procedure's argument"
  "(define (f x) (down x)) (define (down n) (if (<= n 0) 0 (down (- n 1))))")
(assert-exact-accepted "uncalled countdown that tests exact?"
  "(define (f n) (cond ((not (exact? n)) 0) ((<= n 0) 0) (else (f (- n 1)))))")
(assert-exact-accepted "uncalled countdown that converts"
  "(define (f x) (let ((n (inexact->exact x))) (let loop ((i n)) (if (<= i 0) 0 (loop (- i 1))))))")
(define (loop-on n) (string-append "(let loop ((i " n ")) (if (<= i 0) 0 (loop (- i 1))))"))
(assert-float-rejected "uncalled lambda under a let"
  (string-append "(define g (let ((c 0)) (lambda (n) " (loop-on "n") ")))"))
(assert-float-rejected "uncalled lambda another procedure returns"
  (string-append "(define (mk) (lambda (n) " (loop-on "n") "))"))
(assert-float-rejected "uncalled lambda in a list"
  (string-append "(define hs (list (lambda (n) " (loop-on "n") ")))"))
(assert-float-rejected "uncalled lambda assigned later"
  (string-append "(define g #f) (set! g (lambda (n) " (loop-on "n") "))"))
(assert-float-rejected "uncalled local procedure that calls itself"
  "(define (mk) (define (h n) (if (<= n 0) 0 (h (- n 1)))) h)")

;; A built-in that calls f, reached by name or in some other way.
(assert-exact-accepted "map over exact numbers" (string-append f "(map f '(1 2))"))
(assert-exact-accepted "apply on exact numbers" (string-append f "(apply f '(2))"))
(for-each (lambda (e) (assert-float-rejected e (string-append f e)))
  '("(map f '(1e300))" "(apply f '(1e300))" "(define m map) (m f '(1e300))"
    "(define (ap g l) (g f l)) (ap for-each '(1e300))"
    "((if (pair? '()) for-each map) f '(1e300))"
    "(map (lambda (g) (g f '(1e300))) (list map))"
    "(define (g a x) (f a) 1e300) (fold-left g 0 '(1 2))"
    "(define (g a x) (f a) 1e300) (define h fold-left) (h g 0 '(1 2))"
    "(define (g a x) (f a) 1e300) (apply fold-left (list g 0 '(1 2)))"
    "(define k (lambda (p) (apply (car (list fold-left)) p))) (k (list (lambda (a x) (f a) 1e300) 0 '(1 2)))"
    "(define m apply) (m f '(1e300))" "(map map (list f) '((1e300)))"
    "(call-with-values (lambda () 1e300) f)" "(cond (1e300 => f))"))

;; Where the float comes from.
(assert-exact-accepted "countdown from 10" (f-on "10"))
(assert-float-rejected "countdown from 1e300" (f-on "1e300"))
(assert-float-rejected "countdown from a NaN" (f-on "(/ 0. 0.)"))
(assert-float-rejected "count up to a NaN" (up-to "(/ 0. 0.)"))
(assert-float-rejected "count up from a float"
  "(let loop ((i 0.)) (if (>= i 10) i (loop (+ i 1))))")
(assert-float-rejected "= stop on steps of 0.1"
  "(let loop ((i 0)) (if (= i 1.0) i (loop (+ i 0.1))))")
(assert-float-rejected "= stop at a float" "(let loop ((i 0)) (if (= i 1.5) i (loop (+ i 1))))")
(assert-float-rejected "do loop with a float step" "(do ((i 0 (+ i 0.1))) ((= i 1.0) i))")
(assert-float-rejected "do loop counting down a float" "(do ((i 1e300 (- i 1))) ((<= i 0) i))")
(assert-float-rejected "do loop to a float bound"
  "(define (f n) (do ((i 0 (+ i 1))) ((>= i n) i))) (f (sqrt 2))")
(assert-float-rejected "mutual countdown from a float"
  "(define (ev n) (if (<= n 0) #t (od (- n 1)))) (define (od n) (if (<= n 0) #f (ev (- n 1)))) (ev 1e300)")
(assert-exact-accepted "mutual countdown from 10"
  "(define (ev n) (if (<= n 0) #t (od (- n 1)))) (define (od n) (if (<= n 0) #f (ev (- n 1)))) (ev 10)")
(assert-float-rejected "anonymous countdown from a float"
  "(define (g) (let ((h (lambda (self n) (if (<= n 0) 0 (self self (- n 1)))))) (h h 1e300))) (g)")
(assert-exact-accepted "anonymous countdown from 10"
  "(define (g) (let ((h (lambda (self n) (if (<= n 0) 0 (self self (- n 1)))))) (h h 10))) (g)")

;; Structural descent does not depend on its elements.
(assert-exact-accepted "cdr down a list of floats"
  "(define (sum l) (if (null? l) 0 (+ (car l) (sum (cdr l))))) (sum '(1.5 2.5))")

;; Results of built-ins.
(for-each (lambda (e) (assert-float-rejected (string-append "bound " e) (up-to e)))
  '("(sqrt 10)" "(exact->inexact 3)" "(string->number \"1e300\")" "(expt 4 1/2)"
    "(expt 2. 3)" "(expt 2)" "(floor 2.5)" "(max 1 2.)" "(* 2 1.5)" "(/ 5 2.)"
    "(car '(1 2.5))" "(vector-ref '#(1 2.5) 0)" "(cadr (assoc 1 '((1 2.5))))"
    "(list-ref (list 1 2.5) 0)" "(car (cons 1 '(2.5)))" "`2.5" "(car `(,(sqrt 2)))" "(vector-ref `#(,(sqrt 2)) 0)"
    "(car (map sqrt '(1 2)))" "(car (map (lambda (x) (/ x 2.)) '(1 2)))"
    "(fold-left + 0 '(1 2.5))" "(fold-left (lambda (a x) (+ a 0.5)) 0 '(1 2))"
    "(fold-right (lambda (x a) x) 2.5 '())" "(apply + '(1 2.5))" "(apply sqrt '(2))"
    "(apply (lambda (x) x) '(2.5))" "(car (filter (lambda (x) #t) '(2.5)))"
    "(vector-ref (make-vector 3 0.5) 0)" "(some-tool 1)" "(some-tool)"
    "(let ((g sqrt)) (g 2))" "(let-values (((a b) (values 1 2.5))) a)"
    "(let ((x 1)) (set! x 2.5) x)" "(let* ((x 2.5) (y x)) y)"
    "(letrec ((x 2.5)) x)" "(if #t 1 2.5)" "(cond (#f 1) (else 2.5))"
    "(cond ((sqrt 2)) (else 1))" "(cond ((sqrt 2) => (lambda (x) x)) (else 1))"
    "(case 1 ((1) 2.5) (else 1))" "(and 1 2.5)" "(or 2.5 1)" "(when #t 2.5)"
    "(begin 1 2.5)" "((lambda (x) x) 2.5)" "((lambda x (car x)) 2.5)"
    "((case-lambda ((x) x) ((x y) y)) 2.5)" "(guard (e (#t e)) 1)"
    "(call-with-values (lambda () 2.5) (lambda (x) x))"
    "(let ((v (make-vector 3 0))) (vector-set! v 0 2.5) (vector-ref v 0))"
    "(let ((v (make-vector 3 0))) (vector-fill! v 2.5) (car (vector->list v)))"
    "(let ((v (make-vector 3 0)) (put vector-set!)) (put v 0 2.5) (vector-ref v 0))"
    "(let ((v (make-vector 3 0))) (apply vector-set! v '(0 2.5)) (vector-ref v 0))"
    "(do ((i 0 (+ i 1)) (x 0 2.5)) ((>= i 3) x))"
    "(let loop ((l '(1 2)) (x 0)) (if (null? l) x (loop (cdr l) 2.5)))"))
(for-each (lambda (e) (assert-exact-accepted (string-append "bound " e) (up-to e)))
  '("7/2" "(/ 7 2)" "(expt 2 10)" "(quotient 7 2)" "(floor (/ 7 2))" "(length '(1.5 2.5))"
    "(vector-length '#(1.5))" "(string-length \"abc\")" "(char->integer #\\a)"
    "(inexact->exact (floor (sqrt 10)))" "(max 1 2)" "(car '(1 2))"
    "(list-ref '(1 2) (length '(2.5)))" "(vector-ref (make-vector 3) 0)"
    "(expt 2 (floor (/ 7 2)))"
    "(fold-left + 0 '(1 2))" "(apply max '(1 2))" "(length (map sqrt '(1 2)))"
    "(vector-ref (vector 1 2) (inexact->exact 1.))"
    "(let ((v (make-vector 3 0))) (vector-set! v 0 2) (vector-ref v 0))"
    "(let ((x 1)) (set! x 2) x)"))

;; Every modeled built-in, by the level of its result: (car (list 1 (op ...)))
;; is exact when that result is.
(define (up-to-result op args) (up-to (format "(car (list 1 (~a ~a)))" op args)))
(define (each-op ops args verdict)
  (for-each (lambda (op) (verdict (format "bound (~a ~a)" op args) (up-to-result op args))) ops))
(define rounding '(quotient remainder modulo floor ceiling round truncate))
(define joining '(+ - * add1 sub1 abs max min cons list vector cons* append values))
(define readers
  '(car cdr caar cadr cdar cddr caaar caadr cadar caddr cdaar cdadr cddar cdddr
    list-ref list-tail vector-ref reverse list-copy vector->list list->vector vector-copy))
(define finders '(member memv memq assoc assv assq))
(each-op '(= < > <= >= zero? positive? negative? odd? even? number? integer? real?
           exact? inexact? number->string not boolean? pair? null? list? length symbol?
           symbol->string string->symbol char? char=? char<? char>? char<=? char>=?
           char-alphabetic? char-numeric? char-whitespace? char-upcase char-downcase
           char->integer integer->char string? string-length string-ref string=? string<?
           string>? string<=? string>=? substring string-append string->list list->string
           string-copy string-contains string-upcase string-downcase vector? vector-length
           display newline write format eq? eqv? equal? procedure? port? eof-object? void
           error assert fx+ fx-)
  "1.5" assert-exact-accepted)
(each-op (append rounding joining readers) "'(1.5)" assert-float-rejected)
(each-op (append rounding joining readers) "'(1)" assert-exact-accepted)
(each-op (append rounding joining) "'(1/2)" assert-exact-accepted)
(each-op finders "1 '(1.5)" assert-float-rejected)
(each-op finders "1.5 '(1)" assert-exact-accepted)
(each-op finders "1" assert-float-rejected)
(each-op '(filter remove find memp) "(lambda (x) #t) '(1.5)" assert-float-rejected)
(each-op '(filter find for-each exists for-all map) "(lambda (x) #t) '(1)" assert-exact-accepted)
(each-op '(for-each exists for-all) "(lambda (x) #t) '(1.5)" assert-exact-accepted)
(each-op '(exists for-all map vector-map) "(lambda (x) 1.5) '(1)" assert-float-rejected)

;; Only a whole exponent keeps expt exact.
(for-each (lambda (e) (assert-exact-accepted (string-append "exponent " e) (up-to (format "(expt 4 ~a)" e))))
  '("2" "(quotient 5 2)" "(floor 1/2)" "(+ 1 2)" "(length '(1))" "(if #t 1)" "(and 1 2)" "(or 1 2)"
    "(cond (1))" "(cond (#t 1))" "(cond (1 => (lambda (x) x)))" "(car '(1 a \"b\" #\\c))"
    "(vector-ref (make-vector 2) 0)" "(car `(1 x))" "(let loop ((l '(1))) (if (null? l) 1 (loop (cdr l))))"
    "((lambda (x) x) 2)" "(fold-left + 0 '(1))" "(begin 1)" "(let* ((x 1) (x x)) x)"))
(for-each (lambda (e) (assert-float-rejected (string-append "exponent " e) (up-to (format "(expt 4 ~a)" e))))
  '("1/2" "(/ 1 2)" "(car '(1 1/2))" "(inexact->exact .5)" "(expt 2 -1)" "(+ 1/2 1)" "(/ 5 2.)"))

;; Variables that share a name are kept apart.
(assert-exact-accepted "a float x beside a whole x"
  (string-append up "(let ((x 2.5)) (display x)) (let ((x 3)) (display (f x)))"))
(assert-float-rejected "do loop counting up from a float" "(do ((i 0. (+ i 1))) ((>= i 10) i))")

;; Each phase can also run on its own program.
(assert-true "named let phase alone: accepted"
  (null? (analyze-named-let-forms (read-all-expressions (loop-on "10")))))
(assert-true "named let phase alone: rejected"
  (pair? (analyze-named-let-forms (read-all-expressions (loop-on "1e300")))))
;; Phases 5 and 6 use the levels of the program as written, not as rewritten.
(assert-exact-accepted "f called by for-each inside a procedure"
  (string-append f "(define (g) (for-each f '(1 2))) (g)"))

;; (exact? x) proves it, on the branch where it holds.
(define (guarded test) (string-append "(define (f n) (cond (" test " 0) ((<= n 0) 0) (else (f (- n 1))))) (f 1e300)"))
(assert-exact-accepted "not exact? guard" (guarded "(not (exact? n))"))
(assert-exact-accepted "inexact? guard" (guarded "(inexact? n)"))
(assert-exact-accepted "or with a not exact? disjunct" (guarded "(or (not (exact? n)) (> n 99))"))
(assert-float-rejected "exact? on the wrong branch" (guarded "(exact? n)"))
(assert-float-rejected "or that leaves exact? open" (guarded "(and (not (exact? n)) (> n 99))"))
(assert-float-rejected "exact? of another variable"
  "(define m 1) (define (f n) (cond ((not (exact? m)) 0) ((<= n 0) 0) (else (f (- n 1))))) (f 1e300)")
(assert-exact-accepted "exact? around a loop"
  "(define (f n) (if (and (exact? n) (> n 1)) (let loop ((i 0)) (if (>= i n) 0 (loop (+ i 1)))) 0)) (f 2.5)")
(assert-float-rejected "exact? of a variable the program assigns"
  (string-append up "(define m 1) (if (exact? m) (begin (set! m 2.5) (f m)) 0)"))

(newline)
(display "Results: ")
(display pass-count) (display " passed, ")
(display fail-count) (display " failed")
(newline)
(when (> fail-count 0)
  (exit 1))
