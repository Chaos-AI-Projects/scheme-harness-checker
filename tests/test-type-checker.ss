;; test-type-checker.ss
;; Tests for the type checker (Pass 1 constraints + Pass 2 inference).
;;
;; Run with: scheme --libdirs ../src:<packrat-extended-path> --program test-type-checker.ss

(import (rnrs)
        (harness-checker whitelist-checker)
        (harness-checker types)
        (harness-checker pass1-constraints)
        (harness-checker type-infer))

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

(define (assert-true test-name value)
  (assert-equal test-name #t value))

(define (assert-no-errors test-name errors)
  (if (null? errors)
      (begin
        (set! pass-count (+ pass-count 1))
        (display "  PASS: ") (display test-name) (newline))
      (begin
        (set! fail-count (+ fail-count 1))
        (display "  FAIL: ") (display test-name) (newline)
        (display "    expected no errors but got ") (display (length errors))
        (newline))))

(define (assert-error-count test-name expected-count errors)
  (let ((actual (length errors)))
    (if (= expected-count actual)
        (begin
          (set! pass-count (+ pass-count 1))
          (display "  PASS: ") (display test-name) (newline))
        (begin
          (set! fail-count (+ fail-count 1))
          (display "  FAIL: ") (display test-name) (newline)
          (display "    expected ") (display expected-count)
          (display " error(s), got ") (display actual) (newline)))))

(define (assert-has-arity-error test-name fn-name errors)
  (let ((found (exists (lambda (e)
                         (and (eq? (type-error-kind e) 'arity)
                              (eq? (type-error-function e) fn-name)))
                       errors)))
    (if found
        (begin
          (set! pass-count (+ pass-count 1))
          (display "  PASS: ") (display test-name) (newline))
        (begin
          (set! fail-count (+ fail-count 1))
          (display "  FAIL: ") (display test-name) (newline)
          (display "    no arity error for ") (display fn-name) (newline)))))

(define (assert-has-type-error test-name fn-name errors)
  (let ((found (exists (lambda (e)
                         (and (eq? (type-error-kind e) 'type-mismatch)
                              (eq? (type-error-function e) fn-name)))
                       errors)))
    (if found
        (begin
          (set! pass-count (+ pass-count 1))
          (display "  PASS: ") (display test-name) (newline))
        (begin
          (set! fail-count (+ fail-count 1))
          (display "  FAIL: ") (display test-name) (newline)
          (display "    no type error for ") (display fn-name) (newline)))))

;; Load signatures for tests
(define signatures (load-type-signatures "data/type-signatures.scm"))

;; Helper: run both passes and return (constraint-errors . type-errors)
;; under the shipped signatures, or under those and more of the user's own
(define (check-source-types source . more)
  (let* ((signatures (append more signatures))
         (exprs (read-all-expressions source))
         (pass1-result (infer-param-constraints exprs signatures))
         (param-types (car pass1-result))
         (param-arities (cadr pass1-result))
         (p1-errors (caddr pass1-result))
         (p2-errors (check-types exprs signatures param-types param-arities)))
    (cons p1-errors p2-errors)))

(define (get-constraint-errors result) (car result))
(define (get-type-errors result) (cdr result))

;; ===================================================================
;; Test Group: Type System Basics
;; ===================================================================
(display "Test group: types library") (newline)

(assert-true "Number subtype of Any"
  (subtype? type:number type:any))

(assert-true "Null subtype of List"
  (subtype? type:null (make-type-list type:number)))

(assert-true "Number not subtype of String"
  (not (subtype? type:number type:string)))

(assert-true "List Number subtype of List Any"
  (subtype? (make-type-list type:number) (make-type-list type:any)))

(assert-true "type=? same base"
  (type=? type:number type:number))

(assert-true "type=? different base"
  (not (type=? type:number type:string)))

(assert-true "union simplification single"
  (type=? (simplify-union (list type:number)) type:number))

(assert-true "union simplification dedup"
  (type=? (simplify-union (list type:number type:number)) type:number))

;; False is the type of #f alone, so it sits under Bool (HC-77)
(assert-true "False subtype of Bool"
  (subtype? type:false type:bool))

(assert-true "Bool not subtype of False"
  (not (subtype? type:bool type:false)))

(assert-true "union simplification folds False into Bool"
  (type=? (simplify-union (list type:false type:bool)) type:bool))

(assert-true "union simplification keeps False beside Number"
  (type=? (simplify-union (list type:number type:false))
          (make-type-union (list type:number type:false))))

;; ===================================================================
;; Test Group: No Errors on Valid Code
;; ===================================================================
(display "Test group: valid code (no errors)") (newline)

(let ((result (check-source-types "(+ 1 2 3)")))
  (assert-no-errors "variadic arithmetic" (get-type-errors result)))

(let ((result (check-source-types "(string-length \"hello\")")))
  (assert-no-errors "string-length on string literal" (get-type-errors result)))

(let ((result (check-source-types "(car (cons 1 2))")))
  (assert-no-errors "car on cons result" (get-type-errors result)))

(let ((result (check-source-types "(define (f x) (+ x 1)) (f 42)")))
  (assert-no-errors "user function with numeric arg" (get-type-errors result)))

(let ((result (check-source-types "(let ((x 5)) (+ x 3))")))
  (assert-no-errors "let-bound numeric" (get-type-errors result)))

(let ((result (check-source-types "(if #t 1 2)")))
  (assert-no-errors "if expression" (get-type-errors result)))

(let ((result (check-source-types "(map (lambda (x) x) (list 1 2 3))")))
  (assert-no-errors "map with lambda" (get-type-errors result)))

(let ((result (check-source-types "(vector-ref (vector 1 2 3) 0)")))
  (assert-no-errors "vector-ref valid" (get-type-errors result)))

(let ((result (check-source-types
  "(define (fact n) (if (= n 0) 1 (* n (fact (- n 1))))) (fact 5)")))
  (assert-no-errors "factorial" (get-type-errors result)))

(let ((result (check-source-types "(string-append \"a\" \"b\" \"c\")")))
  (assert-no-errors "variadic string-append" (get-type-errors result)))

;; ===================================================================
;; Test Group: Arity Errors
;; ===================================================================
(display "Test group: arity errors") (newline)

(let* ((result (check-source-types "(car 1 2)"))
       (errors (get-type-errors result)))
  (assert-has-arity-error "car takes exactly 1 arg" 'car errors))

(let* ((result (check-source-types "(cons 1)"))
       (errors (get-type-errors result)))
  (assert-has-arity-error "cons takes exactly 2 args" 'cons errors))

(let* ((result (check-source-types "(string-ref \"hello\")"))
       (errors (get-type-errors result)))
  (assert-has-arity-error "string-ref takes 2 args" 'string-ref errors))

(let* ((result (check-source-types "(substring \"hello\" 1 2 3)"))
       (errors (get-type-errors result)))
  (assert-has-arity-error "substring takes 3 args" 'substring errors))

(let* ((result (check-source-types "(modulo 10)"))
       (errors (get-type-errors result)))
  (assert-has-arity-error "modulo takes 2 args" 'modulo errors))

;; ===================================================================
;; Test Group: Type Mismatch Errors
;; ===================================================================
(display "Test group: type mismatch errors") (newline)

(let* ((result (check-source-types "(+ \"hello\" 1)"))
       (errors (get-type-errors result)))
  (assert-has-type-error "string arg to +" '+ errors))

(let* ((result (check-source-types "(string-length 42)"))
       (errors (get-type-errors result)))
  (assert-has-type-error "number arg to string-length" 'string-length errors))

(let* ((result (check-source-types "(char-upcase \"a\")"))
       (errors (get-type-errors result)))
  (assert-has-type-error "string arg to char-upcase" 'char-upcase errors))

(let* ((result (check-source-types "(string-append \"hello\" 42)"))
       (errors (get-type-errors result)))
  (assert-has-type-error "number in string-append" 'string-append errors))

(let* ((result (check-source-types "(+ 1 #t)"))
       (errors (get-type-errors result)))
  (assert-has-type-error "bool arg to +" '+ errors))

(let* ((result (check-source-types "(char->integer \"a\")"))
       (errors (get-type-errors result)))
  (assert-has-type-error "string to char->integer" 'char->integer errors))

;; ===================================================================
;; Test Group: Pass 1 - Constraint Inference
;; ===================================================================
(display "Test group: Pass 1 constraint inference") (newline)

(let* ((result (check-source-types
  "(define (f x) (+ x 1) (car x))"))
       (c-errors (get-constraint-errors result)))
  (assert-error-count "contradictory constraints: Number vs Pair" 1 c-errors))

(let* ((result (check-source-types
  "(define (f x) (+ x 1) (- x 2))"))
       (c-errors (get-constraint-errors result)))
  (assert-no-errors "consistent constraints: both Number" c-errors))

(let* ((result (check-source-types
  "(define (g s) (string-length s) (string-append s \"!\"))"))
       (c-errors (get-constraint-errors result)))
  (assert-no-errors "consistent constraints: both String" c-errors))

(let* ((result (check-source-types
  "(define (h x) (string-length x) (+ x 1))"))
       (c-errors (get-constraint-errors result)))
  (assert-error-count "contradictory: String vs Number" 1 c-errors))

;; ===================================================================
;; Test Group: Let-bound types propagate
;; ===================================================================
(display "Test group: let-bound type propagation") (newline)

(let* ((result (check-source-types
  "(let ((x \"hello\")) (+ x 1))"))
       (errors (get-type-errors result)))
  (assert-has-type-error "let-bound string to +" '+ errors))

(let* ((result (check-source-types
  "(let ((x 42)) (+ x 1))"))
       (errors (get-type-errors result)))
  (assert-no-errors "let-bound number to +" errors))

(let* ((result (check-source-types
  "(let* ((x \"hi\") (y (string-length x))) (+ y 1))"))
       (errors (get-type-errors result)))
  (assert-no-errors "let* chain: string-length returns Number" errors))

;; ===================================================================
;; Test Group: Variadic functions
;; ===================================================================
(display "Test group: variadic functions") (newline)

(let* ((result (check-source-types "(+ 1 2 3 4 5)"))
       (errors (get-type-errors result)))
  (assert-no-errors "many args to +" errors))

(let* ((result (check-source-types "(string-append)")))
  (assert-no-errors "zero args to string-append" (get-type-errors result)))

(let* ((result (check-source-types "(list 1 \"a\" #t)")))
  (assert-no-errors "list accepts any args" (get-type-errors result)))

;; ===================================================================
;; Test Group: Quoted data types
;; ===================================================================
(display "Test group: quoted data") (newline)

(let* ((result (check-source-types "(+ 'hello 1)"))
       (errors (get-type-errors result)))
  (assert-has-type-error "quoted symbol to +" '+ errors))

(let* ((result (check-source-types "(string-length '())"))
       (errors (get-type-errors result)))
  (assert-has-type-error "null to string-length" 'string-length errors))

;; ===================================================================
;; Test Group: Higher-order functions
;; ===================================================================
(display "Test group: higher-order functions") (newline)

(let* ((result (check-source-types "(map + (list 1 2 3))"))
       (errors (get-type-errors result)))
  (assert-no-errors "map with + and list" errors))

(let* ((result (check-source-types "(filter odd? (list 1 2 3 4))"))
       (errors (get-type-errors result)))
  (assert-no-errors "filter with odd? and list" errors))

;; ===================================================================
;; Test Group: Complex programs
;; ===================================================================
(display "Test group: complex programs") (newline)

(let* ((result (check-source-types
  "(define (fib n)
     (if (< n 2)
         n
         (+ (fib (- n 1)) (fib (- n 2)))))
   (fib 10)")))
  (assert-no-errors "fibonacci" (get-type-errors result))
  (assert-no-errors "fibonacci constraints" (get-constraint-errors result)))

(let* ((result (check-source-types
  "(define (quicksort lst)
     (if (null? lst)
         '()
         (let ((pivot (car lst))
               (rest (cdr lst)))
           (append
             (quicksort (filter (lambda (x) (< x pivot)) rest))
             (list pivot)
             (quicksort (filter (lambda (x) (>= x pivot)) rest))))))
   (quicksort (list 3 1 4 1 5))")))
  (assert-no-errors "quicksort" (get-type-errors result))
  (assert-no-errors "quicksort constraints" (get-constraint-errors result)))

;; ===================================================================
;; Test Group: Edge cases
;; ===================================================================
(display "Test group: edge cases") (newline)

;; apply - should not error since it's typed loosely
(let* ((result (check-source-types "(apply + (list 1 2 3))")))
  (assert-no-errors "apply with +" (get-type-errors result)))

;; Nested function calls
(let* ((result (check-source-types "(+ (string-length \"hi\") 1)"))
       (errors (get-type-errors result)))
  (assert-no-errors "nested: string-length returns Number to +" errors))

;; Unknown function (not in signatures) - no error
(let* ((result (check-source-types "(define (f x) (f x))")))
  (assert-no-errors "recursive call to user fn" (get-type-errors result)))

;; ===================================================================
;; Test Group: Consolidated contradiction errors
;; ===================================================================
(display "Test group: consolidated contradiction errors") (newline)

(let* ((result (check-source-types
  "(define (f x) (+ x 1) (car x) (string-length x))"))
       (c-errors (get-constraint-errors result)))
  (assert-error-count "three-way contradiction emits single error" 1 c-errors))

;; ===================================================================
;; Test Group: User-defined function arity
;; ===================================================================
(display "Test group: user-defined function arity") (newline)

(let* ((result (check-source-types "(define (f x y) (+ x y)) (f 1)"))
       (errors (get-type-errors result)))
  (assert-has-arity-error "user fn too few args" 'f errors))

(let* ((result (check-source-types "(define (f x) (+ x 1)) (f 1 2 3)"))
       (errors (get-type-errors result)))
  (assert-has-arity-error "user fn too many args" 'f errors))

(let* ((result (check-source-types "(define (f x y) (+ x y)) (f 1 2)"))
       (errors (get-type-errors result)))
  (assert-no-errors "user fn correct arity" errors))

(let* ((result (check-source-types "(define (f) 42) (f 1)"))
       (errors (get-type-errors result)))
  (assert-has-arity-error "zero-param fn called with args" 'f errors))

;; ===================================================================
;; Test Group: Body type inference with Pass 1 constraints
;; ===================================================================
(display "Test group: body type inference") (newline)

;; x is constrained to Number by +, y is bound to x (Number),
;; so string-length on y is a type error
(let* ((result (check-source-types
  "(define (f x) (+ x 1) (let ((y x)) (string-length y)))"))
       (errors (get-type-errors result)))
  (assert-has-type-error "body inference catches let-bound constraint violation"
    'string-length errors))

;; Verify that body inference doesn't produce false positives
(let* ((result (check-source-types
  "(define (f x) (+ x 1) (let ((y x)) (* y 2)))"))
       (errors (get-type-errors result)))
  (assert-no-errors "body inference no false positive" errors))

;; ===================================================================
;; Test Group: Record Types
;; ===================================================================
(display "Test group: record types") (newline)

;; --- Construction and predicates ---
(let ((r (make-type-record '((name . #(base String)) (age . #(base Number)))
                           '(name age))))
  (assert-true "type-record? on record" (type-record? r))
  (assert-true "type-record? false on base" (not (type-record? type:number)))
  (assert-equal "record-fields length" 2 (length (type-record-fields r)))
  (assert-equal "record-required" '(name age) (type-record-required r)))

;; --- record-field-type ---
(let ((r (make-type-record (list (cons 'x type:number) (cons 'y type:string))
                           '(x))))
  (assert-true "record-field-type existing field"
    (type=? (record-field-type r 'x) type:number))
  (assert-true "record-field-type second field"
    (type=? (record-field-type r 'y) type:string))
  (assert-equal "record-field-type missing field" #f (record-field-type r 'z)))

;; --- type=? for records ---
(let ((r1 (make-type-record (list (cons 'a type:number) (cons 'b type:string))
                            '(a)))
      (r2 (make-type-record (list (cons 'b type:string) (cons 'a type:number))
                            '(a)))
      (r3 (make-type-record (list (cons 'a type:number) (cons 'b type:string))
                            '(a b))))
  (assert-true "type=? records same fields different order" (type=? r1 r2))
  (assert-true "type=? records different required" (not (type=? r1 r3))))

;; --- Subtype: width subtyping ---
(let ((wider (make-type-record
               (list (cons 'x type:number) (cons 'y type:string) (cons 'z type:bool))
               '(x y z)))
      (narrower (make-type-record
                  (list (cons 'x type:number) (cons 'y type:string))
                  '(x y))))
  (assert-true "wider record is subtype of narrower"
    (subtype? wider narrower))
  (assert-true "narrower record is NOT subtype of wider"
    (not (subtype? narrower wider))))

;; --- Subtype: covariant field types ---
(let ((sub (make-type-record
             (list (cons 'items (make-type-list type:number)))
             '(items)))
      (sup (make-type-record
             (list (cons 'items (make-type-list type:any)))
             '(items))))
  (assert-true "record subtype with covariant field"
    (subtype? sub sup))
  (assert-true "record not subtype with contravariant field"
    (not (subtype? sup sub))))

;; --- Subtype: required field compatibility ---
(let ((r-required (make-type-record
                    (list (cons 'x type:number))
                    '(x)))
      (r-optional (make-type-record
                    (list (cons 'x type:number))
                    '())))
  ;; A record where x is required is a subtype of one where x is optional
  (assert-true "required field subtype of optional"
    (subtype? r-required r-optional))
  ;; But not vice versa: optional cannot satisfy required
  (assert-true "optional field NOT subtype of required"
    (not (subtype? r-optional r-required))))

;; --- Record subtype of Any ---
(let ((r (make-type-record (list (cons 'a type:number)) '(a))))
  (assert-true "record subtype of Any" (subtype? r type:any)))

;; --- type->string for records ---
(let ((r (make-type-record (list (cons 'name type:string) (cons 'age type:number))
                           '(name))))
  (assert-equal "type->string record"
    "(Record (name: String) (age?: Number))"
    (type->string r)))

;; --- parse-type-sexpr for records ---
(let ((r (parse-type-sexpr '(Record ((name String) (age Number)) (name)))))
  (assert-true "parse record type is record" (type-record? r))
  (assert-true "parse record field name type"
    (type=? (record-field-type r 'name) type:string))
  (assert-true "parse record field age type"
    (type=? (record-field-type r 'age) type:number))
  (assert-equal "parse record required" '(name) (type-record-required r)))

(let ((r (parse-type-sexpr '(Record ((items (List Number)))))))
  (assert-true "parse record without required" (type-record? r))
  (assert-equal "parse record empty required" '() (type-record-required r))
  (assert-true "parse record nested type"
    (type=? (record-field-type r 'items) (make-type-list type:number))))

;; --- Union with records (point 4: keep as separate members) ---
(let* ((r1 (make-type-record (list (cons 'x type:number)) '(x)))
       (r2 (make-type-record (list (cons 'y type:string)) '(y)))
       (u (simplify-union (list r1 r2))))
  (assert-true "union of different records stays union"
    (type-union? u))
  (assert-equal "union of different records has 2 members"
    2 (length (type-union-members u))))

;; Identical records in union collapse
(let* ((r1 (make-type-record (list (cons 'x type:number)) '(x)))
       (r2 (make-type-record (list (cons 'x type:number)) '(x)))
       (u (simplify-union (list r1 r2))))
  (assert-true "union of identical records collapses"
    (type-record? u)))

;; ===================================================================
;; Test Group: do loops (HC-70)
;; ===================================================================
(display "Test group: do loops") (newline)

;; HC-53 parameters mutant, HumanEval_59_largest_prime_factor
(let ((result (check-source-types
               "(define (f n) (do ((f 2 (+ \"x\" 1))) ((> f n) n)))")))
  (assert-has-type-error "do step expression is type-checked" '+
    (get-type-errors result)))

(let ((result (check-source-types "(do ((i (+ \"x\" 1) 0)) (#t 0))")))
  (assert-has-type-error "do init expression is type-checked" '+
    (get-type-errors result)))

(let ((result (check-source-types "(do ((i 0 (+ i 1))) ((> \"x\" 3) i))")))
  (assert-has-type-error "do test expression is type-checked" '>
    (get-type-errors result)))

(let ((result (check-source-types "(do ((i 0 (+ i 1))) ((> i 3) (+ \"x\" i)))")))
  (assert-has-type-error "do result expression is type-checked" '+
    (get-type-errors result)))

(let ((result (check-source-types "(do ((i 0 (+ i 1))) ((> i 3) i) (+ \"x\" i))")))
  (assert-has-type-error "do body command is type-checked" '+
    (get-type-errors result)))

;; Inits see the outer binding, steps see the loop variable
(let ((result (check-source-types "(let ((i \"a\")) (do ((i (+ i 1) (+ i 1))) ((> i 3) i)))")))
  (assert-has-type-error "do init sees the outer binding" '+
    (get-type-errors result)))

(let ((result (check-source-types "(let ((i \"a\")) (do ((i 0 (+ i 1))) ((> i 3) i) (+ i 1)))")))
  (assert-no-errors "do step, test and body see the loop variable"
    (get-type-errors result)))

(let ((result (check-source-types "(let ((n \"a\")) (do ((i 0 (+ i 1))) ((> i 3) (string-length n))))")))
  (assert-no-errors "do keeps the outer env for non-loop names"
    (get-type-errors result)))

(let ((result (check-source-types "(define (g n) (do ((i 0 (+ i 1)) (acc '() (cons i acc))) ((= i n) acc)))")))
  (assert-no-errors "valid do loop has no type errors"
    (get-type-errors result)))

;; A bound name shadows a builtin's signature, whatever its inferred type
(let ((result (check-source-types "(define (g n) (do ((max 0 (+ max 1))) ((= max n) max)))")))
  (assert-no-errors "do loop variable named after a builtin shadows it"
    (get-type-errors result)))

(let ((result (check-source-types "((lambda (max) (+ max 1)) 3)")))
  (assert-no-errors "lambda parameter named after a builtin shadows it"
    (get-type-errors result)))

(let ((result (check-source-types "(+ 1 max)")))
  (assert-has-type-error "an unbound builtin name still has its signature" '+
    (get-type-errors result)))

;; A do with no result expressions returns an unspecified value, not Void
(let ((result (check-source-types "(+ 1 (do ((i 0 (+ i 1))) ((= i 3))))")))
  (assert-no-errors "do with no result expressions is typed Any"
    (get-type-errors result)))

;; An and narrows a symbol it has tested: later operands see it without Bool
;; (HC-77, from nemotron-3-ultra-cloud's HumanEval_124_valid_date attempt)
(let ((result (check-source-types
               "(define (valid? s) (let ((month (string->number s))) (and month (>= month 1))))")))
  (assert-no-errors "and narrows (U Number Bool) for later operands"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (valid? s) (do ((i 0 (+ i 1))) ((= i 1) #t) (let ((month (string->number s))) (and month (>= month 1)))))")))
  (assert-no-errors "and narrows inside a do body"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f s) (let ((m (string->number s))) (and m (> m 0) (< m 13))))")))
  (assert-no-errors "narrowing holds for every later operand"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f s) (let ((m (string->number s))) (and (>= m 1) m)))")))
  (assert-has-type-error "an operand before the test is not narrowed" '>=
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f s) (let ((m (string->number s))) (and m (>= m 1)) (>= m 1)))")))
  (assert-error-count "narrowing does not outlive the and" 1
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f s) (let ((m (string->number s))) (or m (>= m 1))))")))
  (assert-has-type-error "or does not narrow" '>=
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f s) (let ((m (string->number s))) (and (string? s) (>= m 1))))")))
  (assert-has-type-error "a test of another expression does not narrow" '>=
    (get-type-errors result)))

;; Only #f leaves the union: a Bool may be #t, which a truthy test keeps
(let ((result (check-source-types
               "(define (f c) (let ((x (if c 1 #t))) (and x (+ x 1))))")))
  (assert-has-type-error "and keeps a #t branch in the union" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f c) (let ((x (if c 1 (= c 0)))) (and x (+ x 1))))")))
  (assert-has-type-error "and keeps a predicate's Bool in the union" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f c) (let ((x (if c 1 #f))) (and x (+ x 1))))")))
  (assert-no-errors "and drops a literal #f branch"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f k al) (let ((p (assoc k al))) (and p (cdr p))))")))
  (assert-no-errors "and narrows assoc's #f for later operands"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f k al) (let ((p (assoc k al))) (cdr p)))")))
  (assert-has-type-error "assoc's result is not a pair until tested" 'cdr
    (get-type-errors result)))

;; An and of two or more operands may itself return #f, narrowed or not
(let ((result (check-source-types
               "(define (f s) (let* ((m (string->number s)) (v (and m (>= m 1) m))) (+ v 1)))")))
  (assert-has-type-error "an and returning its narrowed symbol may still be #f" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f s) (+ (and (string? s) 5) 1))")))
  (assert-has-type-error "an and's value includes #f" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f s) (let ((m (string->number s))) (+ (and m) 1)))")))
  (assert-has-type-error "a one-operand and is its operand" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (+ (and 5) 1))")))
  (assert-no-errors "a one-operand and adds no #f"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f x y) (+ (and x y) 1))")))
  (assert-no-errors "an and of Any stays Any"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f x) (if (and (number? x) (> x 0)) 1 2)) (define (g x) (filter (lambda (y) (and (number? y) (> y 0))) x))")))
  (assert-no-errors "a predicate and still types as Bool"
    (get-type-errors result)))

;; Every #f-or-value builtin narrows the same way, and is rejected untested
(for-each
 (lambda (case)
   (let ((call (car case)) (use (cadr case)) (op (caddr case)))
     (let ((narrowed (check-source-types
                      (string-append "(define (f k al) (let ((p " call ")) (and p " use ")))")))
           (bare (check-source-types
                  (string-append "(define (f k al) (let ((p " call ")) " use "))"))))
       (assert-no-errors (string-append "and narrows " call)
         (get-type-errors narrowed))
       (assert-has-type-error (string-append call " is not narrowed untested") op
         (get-type-errors bare)))))
 '(("(assv k al)" "(cdr p)" cdr)
   ("(assq k al)" "(cdr p)" cdr)
   ("(member k al)" "(car p)" car)
   ("(memv k al)" "(car p)" car)
   ("(memq k al)" "(car p)" car)
   ("(string-contains k al)" "(+ p 1)" +)))

;; Malformed do forms are not the type pass's to reject, and must not crash it
(define (crashes? source)
  (guard (e (#t #t))
    (check-source-types source)
    #f))

(assert-true "bare (do) does not crash the type pass"
  (not (crashes? "(do)")))

(assert-true "do with no test clause does not crash the type pass"
  (not (crashes? "(do ((i 0)))")))

;; ===================================================================
;; Test Group: set! widens a let-bound variable (HC-78)
;; ===================================================================
(display "Test group: set! widening") (newline)

;; From anthropic-claude-opus-5.5's HumanEval_20_find_closest_elements attempt:
;; the guarded (< d best-d) passes, while the unguarded (<= best-a best-b)
;; after the loop is still rejected, since a list of one leaves both #f
(let ((result (check-source-types
               "(define (closest numbers)
                  (let* ((v (list->vector numbers)) (n (vector-length v))
                         (best-a #f) (best-b #f) (best-d #f))
                    (do ((i 0 (+ i 1))) ((= i n))
                      (do ((j (+ i 1) (+ j 1))) ((= j n))
                        (let* ((a (vector-ref v i)) (b (vector-ref v j)) (d (abs (- a b))))
                          (when (or (not best-d) (< d best-d))
                            (set! best-d d) (set! best-a a) (set! best-b b)))))
                    (if (<= best-a best-b) (list best-a best-b) (list best-b best-a))))")))
  (assert-error-count "best-so-far loop: only the unguarded use is rejected" 2
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f xs) (let ((best #f)) (for-each (lambda (x) (when (< x best) (set! best x))) xs) best))")))
  (assert-has-type-error "a set! of Any keeps the #f the variable started with" '<
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f xs) (let ((best 0)) (set! best #f) (for-each (lambda (x) (set! best x)) xs) (< 1 best)))")))
  (assert-has-type-error "a set! of #f is kept beside Any" '<
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f xs) (let ((best #f)) (for-each (lambda (x) (when (or (not best) (< x best)) (set! best x))) xs) best))")))
  (assert-no-errors "set! inside a for-each lambda widens"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((best #f)) (set! best (length l)) (or (not best) (< 1 best))))")))
  (assert-no-errors "let: set! of a Number widens #f to (U Number False)"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let* ((best #f)) (set! best (length l)) (or (not best) (< 1 best))))")))
  (assert-no-errors "let*: set! widens"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (letrec ((best #f)) (set! best (length l)) (or (not best) (< 1 best))))")))
  (assert-no-errors "letrec: set! widens"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let loop ((best #f)) (set! best (length l)) (or (not best) (< 1 best))))")))
  (assert-no-errors "named let: set! widens"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((best #f)) (set! best (length l)) (< 1 best)))")))
  (assert-has-type-error "widening keeps the #f the variable started with" '<
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (let ((n 0)) (set! n \"x\") (+ n 1)))")))
  (assert-has-type-error "widening adds a set! value of another type" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (let ((n 0)) (set! n (string-length \"x\")) (+ n 1)))")))
  (assert-no-errors "a set! of the same type changes nothing"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (let ((n 0)) (set! n (car 1)) n))")))
  (assert-error-count "errors in a set! body are reported once" 1
    (get-type-errors result)))

;; cons returns (Pair a b) over signature type variables, which no List
;; accepts, so a set! of it must widen to Any (qwen3.5-latest's HumanEval_34)
(let ((result (check-source-types
               "(define (f l) (let ((acc '())) (for-each (lambda (x) (set! acc (cons x acc))) l) (reverse acc)))")))
  (assert-no-errors "an accumulator consed by set! stays a list"
    (get-type-errors result)))

;; An if of a Number and an Any types as (U Number Any): an Any inside a
;; union widens to Any too (gemma4-31b-cloud's HumanEval_36 attempt 3)
(let ((result (check-source-types
               "(define (f c x) (let ((n 0)) (set! n (if c 0 x)) (+ n 1)))")))
  (assert-no-errors "a set! of a union holding Any widens to Any"
    (get-type-errors result)))

(assert-true "a let with no body does not crash the set! scan"
  (not (crashes? "(let ((x 1)))")))

;; An inner let probing inside an outer probe restores the outer log
(let ((result (check-source-types
               "(define (f) (let ((n 0)) (let ((k 0)) (set! k 1) (set! n \"s\")) (+ n 1)))")))
  (assert-has-type-error "a set! inside a nested probing let widens the outer variable" '+
    (get-type-errors result)))

;; A set! of a name an inner binding shadows does not widen the outer one
(let ((result (check-source-types
               "(define (f) (let ((n 0)) (let ((n \"a\")) (set! n \"b\") n) (+ n 1)))")))
  (assert-no-errors "a set! of a let-shadowed name stays inside"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((n 0)) (for-each (lambda (n) (set! n \"x\")) l) (+ n 1)))")))
  (assert-no-errors "a set! of a lambda parameter stays inside"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((n 0)) (for-each (lambda (m) (set! n \"x\")) l) (+ n 1)))")))
  (assert-has-type-error "a set! inside a lambda of another name widens" '+
    (get-type-errors result)))

;; (or (not x) e): e runs only when x is truthy, so x loses its #f there
(let ((result (check-source-types
               "(define (f s) (let ((m (string->number s))) (or (not m) (>= m 1))))")))
  (assert-no-errors "or after (not m) narrows m"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f s) (let ((m (string->number s))) (or (not (string? s)) (>= m 1))))")))
  (assert-has-type-error "or after (not <non-symbol>) narrows nothing" '>=
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f s) (let ((m (string->number s))) (or (not m) (>= m 1)) (>= m 1)))")))
  (assert-error-count "or narrowing does not outlive the or" 1
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f s not) (let ((m (string->number s))) (or (not m) (>= m 1))))")))
  (assert-has-type-error "a rebound not narrows nothing" '>=
    (get-type-errors result)))

;; A set! belongs to the binding it assigns
(let ((result (check-source-types
               "(define (f l) (let ((n 0)) (define (g n) (set! n \"x\") n) (g 1) (+ n (length l))))")))
  (assert-no-errors "a set! of an inner define's parameter stays inside"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((n 0)) (define g (lambda (n) (set! n \"x\") n)) (g 1) (+ n (length l))))")))
  (assert-no-errors "a set! of an inner lambda define's parameter stays inside"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((n 0)) (do ((n l (cdr n))) ((null? n)) (set! n (list 1 2))) (+ n 1)))")))
  (assert-no-errors "a set! of a do variable stays inside"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (let ((n 0)) (set! n 1) (let* ((n \"a\") (u (lambda () (set! n \"b\")))) (u)) (+ n 1)))")))
  (assert-no-errors "a set! in a let* init closure stays with the let* variable"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (let ((n 0)) (define (g) (define n \"a\") (set! n \"b\") n) (g) (+ n 1)))")))
  (assert-no-errors "a set! of an inner defined variable stays inside"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (let ((n 0)) (define (g) (begin (define n \"a\")) (set! n \"b\") n) (g) (+ n 1)))")))
  (assert-no-errors "a set! of a variable defined in a spliced begin stays inside"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (let ((n 0)) (let n ((i 0)) (set! n \"b\")) (+ n 1)))")))
  (assert-no-errors "a set! of a named let's own name stays inside"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (g a) a) (define (f l) (let ((n 0)) (define (g n) (set! n \"x\") n) (g 1) (+ n (length l))))")))
  (assert-no-errors "an inner define of a top-level function's name keeps its own parameters"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (let ((n 0)) (define (g m) (set! n \"x\")) (g 1) (+ n 1)))")))
  (assert-has-type-error "a set! in an inner define still reaches the outer variable" '+
    (get-type-errors result)))

;; Every set! that can run is seen: init closures, case clauses, copies
(let ((result (check-source-types
               "(define (f xs) (let* ((best #f) (upd (lambda (x) (when (or (not best) (< x best)) (set! best x))))) (for-each upd xs) (or (not best) (< best 9))))")))
  (assert-no-errors "let*: a set! in an init closure widens"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f xs) (letrec ((best #f) (upd (lambda (x) (when (or (not best) (< x best)) (set! best x))))) (for-each upd xs) (or (not best) (< best 9))))")))
  (assert-no-errors "letrec: a set! in an init closure widens"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f xs) (letrec* ((best #f) (upd (lambda (x) (when (or (not best) (< x best)) (set! best x))))) (for-each upd xs) (or (not best) (< best 9))))")))
  (assert-no-errors "letrec*: a set! in an init closure widens"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (letrec ((n 0) (u (lambda () (set! n \"x\")))) (u) (+ n 1)))")))
  (assert-has-type-error "letrec: a set! in an init closure adds its type" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f xs) (let ((best #f)) (for-each (lambda (x) (case x ((1 2) (set! best x)) (else (set! best 3)))) xs) (or (not best) (< best 100))))")))
  (assert-no-errors "a set! in a case clause widens"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f x) (case x ((1) (+ \"a\" 1)) (else 0)))")))
  (assert-has-type-error "a case clause is checked" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f x) (+ 1 (case x ((1) \"a\") (else 0))))")))
  (assert-no-errors "a case is typed Any"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f xs) (let ((a #f) (b #f)) (for-each (lambda (x) (when (or (not a) (< x a)) (set! b a) (set! a x))) xs) (or (not b) (< b 100))))")))
  (assert-no-errors "a copy of a widened variable widens"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (let ((a 0) (b 0) (c 0)) (set! c b) (set! b a) (set! a \"x\") (+ c 1)))")))
  (assert-has-type-error "a copy brings the copied variable's types" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (let ((k 0)) (set! k (lambda () k)) k))")))
  (assert-no-errors "a variable that is assigned itself in a closure reaches a fixed point"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (let ((k 0)) (set! k (lambda () k)) (+ k 1)))")))
  (assert-has-type-error "a variable set! to a closure over itself is a procedure" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (let ((k 0)) (set! k (lambda r k)) (+ k 1)))")))
  (assert-has-type-error "a variable set! to a variadic closure over itself is a procedure" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((k (lambda (x) 1))) (set! k (lambda (a b . r) 1)) (for-each k l)))")))
  (assert-has-type-error "a set! procedure keeps its least argument count" 'for-each
    (get-type-errors result)))

;; A chain of copies carries a type one variable further in each pass
(define (copy-chain n)
  (let ((v (lambda (i) (string-append "v" (number->string i)))))
    (let loop ((i 0) (bindings "") (copies ""))
      (if (= i n)
          (string-append "(define (f) (let (" bindings "(" (v n) " 0)) " copies
                         "(set! " (v n) " \"x\") (+ v0 1)))")
          (loop (+ i 1)
                (string-append bindings "(" (v i) " 0) ")
                (string-append copies "(set! " (v i) " " (v (+ i 1)) ") "))))))

(assert-has-type-error "a type copied through twelve variables arrives" '+
  (get-type-errors (check-source-types (copy-chain 12))))

;; if, when, unless and cond narrow what they test (HC-136)
(let ((result (check-source-types
               "(define (f l) (let ((prev (car l)) (total 0)) (for-each (lambda (x) (when prev (set! total (+ total prev))) (set! prev #f)) l) total))")))
  (assert-no-errors "when narrows"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((prev (car l)) (total 0)) (for-each (lambda (x) (unless (not prev) (set! total (+ total prev))) (set! prev #f)) l) total))")))
  (assert-no-errors "unless (not x) narrows"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((prev (car l)) (total 0)) (for-each (lambda (x) (if prev (set! total (+ total prev))) (set! prev #f)) l) total))")))
  (assert-no-errors "if narrows its then branch"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((prev (car l)) (total 0)) (for-each (lambda (x) (if (not prev) 0 (set! total (+ total prev))) (set! prev #f)) l) total))")))
  (assert-no-errors "if (not x) narrows its else branch"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((prev (car l)) (total 0)) (for-each (lambda (x) (cond (prev (set! total (+ total prev)))) (set! prev #f)) l) total))")))
  (assert-no-errors "cond narrows a clause's body"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((prev (car l)) (total 0)) (for-each (lambda (x) (if (and prev (< x 3)) (set! total (+ total prev))) (set! prev #f)) l) total))")))
  (assert-no-errors "an and test narrows every operand's variable"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((prev (car l)) (total 0)) (for-each (lambda (x) (if (or (< x 3) (not prev)) 0 (set! total (+ total prev))) (set! prev #f)) l) total))")))
  (assert-no-errors "a false or narrows every operand's variable"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((prev (car l)) (total 0)) (for-each (lambda (x) (if (or prev (< x 3)) (set! total (+ total prev))) (set! prev #f)) l) total))")))
  (assert-has-type-error "a true or narrows nothing" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((prev (car l)) (total 0)) (for-each (lambda (x) (if (and (not prev) (< x 3)) 0 (set! total (+ total prev))) (set! prev #f)) l) total))")))
  (assert-has-type-error "a false and narrows nothing" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((prev (car l)) (total 0)) (for-each (lambda (x) (when prev 1) (set! total (+ total prev)) (set! prev #f)) l) total))")))
  (assert-has-type-error "when does not narrow after itself" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((prev (car l)) (total 0)) (for-each (lambda (x) (if prev 0 (set! total (+ total prev))) (set! prev #f)) l) total))")))
  (assert-has-type-error "if does not narrow its else branch by a true test" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((prev (car l)) (total 0)) (for-each (lambda (x) (unless prev (set! total (+ total prev))) (set! prev #f)) l) total))")))
  (assert-has-type-error "unless does not narrow by a true test" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((cur (list 1 2)) (out 0)) (for-each (lambda (x) (if (null? cur) (set! out 1) (set! out (car cur))) (set! cur '())) l) out))")))
  (assert-no-errors "a failed null? drops Null"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((cur (list 1 2)) (out 0)) (for-each (lambda (x) (when (pair? cur) (set! out (car cur))) (set! cur '())) l) out))")))
  (assert-no-errors "pair? drops Null"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((cur (list 1 2)) (out 0)) (for-each (lambda (x) (when (null? cur) (set! out (car cur))) (set! cur '())) l) out))")))
  (assert-has-type-error "a true null? does not drop Null" 'car
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((cur (list 1 2)) (out 0)) (for-each (lambda (x) (unless (pair? cur) (set! out (car cur))) (set! cur '())) l) out))")))
  (assert-has-type-error "a failed pair? drops nothing" 'car
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (null? x) #f) (define (f l) (let ((cur (list 1 2)) (out 0)) (for-each (lambda (x) (if (null? cur) (set! out 1) (set! out (car cur))) (set! cur '())) l) out))")))
  (assert-has-type-error "a rebound null? narrows nothing" 'car
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (let ((v 0)) (set! v \"s\") (if (string? v) (string-length v) (+ v 1))))")))
  (assert-no-errors "string? and number? split a union"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (let ((v 0)) (set! v \"s\") (if (number? v) (+ v 1) (string-length v))))")))
  (assert-no-errors "number? narrows"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (let ((v 0)) (set! v \"s\") (if (string? v) (+ v 1) 0)))")))
  (assert-has-type-error "string? keeps the String" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f xs) (let ((best #f)) (for-each (lambda (x) (cond ((not best) (set! best x)) ((< x best) (set! best x)))) xs) best))")))
  (assert-no-errors "the cond form of the best-so-far loop"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f xs) (let ((best #f)) (for-each (lambda (x) (if (not best) (set! best x) (if (< x best) (set! best x)))) xs) best))")))
  (assert-no-errors "the if form of the best-so-far loop"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((cur (length l)) (n 0)) (do ((i 0 (+ i 1))) ((not cur) n) (set! n (+ n cur)) (set! cur #f))))")))
  (assert-no-errors "a do exit test narrows the commands"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((cur #f)) (do ((i 0 (+ i 1))) (cur (+ cur 1)) (set! cur i))))")))
  (assert-no-errors "a do exit test narrows the results"
    (get-type-errors result)))

;; A set! ends the narrowing, in the test or later, and so does a loop back
(let ((result (check-source-types
               "(define (f l) (let ((m (length l))) (set! m #f) (when m (+ m 1))))")))
  (assert-no-errors "the narrowed variable"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((m (length l))) (set! m #f) (when m (set! m #f) (+ m 1))))")))
  (assert-has-type-error "a set! ends the narrowing for what follows" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((m (length l))) (set! m #f) (and m (begin (set! m #f) #t) (+ m 1))))")))
  (assert-has-type-error "a set! in an operand ends an and's narrowing" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((m (length l))) (set! m #f) (when (and m (begin (set! m #f) #t)) (+ m 1))))")))
  (assert-has-type-error "a set! in the test ends its narrowing" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((m (length l))) (set! m #f) (when m (let ((k (begin (set! m #f) 1))) (+ m k)))))")))
  (assert-has-type-error "a set! in a let init ends the narrowing in its body" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((m (length l))) (set! m #f) (when m (let* ((j (begin (set! m #f) 1)) (k (+ m 1))) k))))")))
  (assert-has-type-error "a set! in a let* init ends the narrowing in the next" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((m (length l))) (set! m #f) (when m (for-each (lambda (x) (+ m 1) (set! m #f)) l))))")))
  (assert-has-type-error "a set! later in a lambda reaches its start" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((m (length l))) (set! m #f) (when m (let loop ((i 0)) (+ m 1) (set! m #f) (loop 1)))))")))
  (assert-has-type-error "a set! later in a named let reaches its start" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((m (length l))) (set! m #f) (when m (do ((i 0 (+ i 1))) ((= i 3)) (+ m 1) (set! m #f)))))")))
  (assert-has-type-error "a set! later in a do reaches its start" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((m (length l))) (set! m #f) (do ((i 0 (begin (set! m #f) 1))) ((not m)) (+ m 1) (set! m #f) (+ m 1))))")))
  (assert-has-type-error "a set! in a do step ends the test's narrowing" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((m (length l))) (set! m #f) (when m (let () (define (g) (+ m 1) (set! m #f)) (g) (g)))))")))
  (assert-has-type-error "a set! in a define's body reaches its start" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((m (length l))) (set! m #f) (let ((k 0)) (when m (set! k 1) (+ m k)))))")))
  (assert-no-errors "a set! of another variable keeps the narrowing"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (let ((n 0)) (let ((n #f)) (when n (set! n 1))) (+ n 1)))")))
  (assert-no-errors "a use after an inner variable of the name is set! keeps the outer type"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((cur (length l))) (set! cur #f) (do ((i 0 (+ i cur))) ((not cur) i) 1)))")))
  (assert-no-errors "a do exit test narrows the steps"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((cur (length l))) (do ((i 0 (+ i cur))) ((not cur) i) (set! cur #f))))")))
  (assert-has-type-error "a set! in a do command reaches the steps" '+
    (get-type-errors result)))

;; Only a set! widens: an init's own union with an Any in it stays
(let ((result (check-source-types
               "(define (f c y) (let ((x (if c 0 y))) (+ x 1)))")))
  (assert-has-type-error "an init's type is kept when nothing assigns the variable" '+
    (get-type-errors result)))

(for-each
 (lambda (source)
   (assert-equal (string-append source " names only the live branch's type") '("Number")
     (map type-error-actual (get-type-errors (check-source-types source)))))
 '("(let ((x #f)) (string-length (cond (x x) (else 0))))"
   "(let ((x #f)) (string-length (if x x 0)))"))

;; A set! of a value that passes the test keeps the narrowing
(let ((result (check-source-types
               "(define (f l) (let ((best #f)) (set! best (car l)) (and best (begin (set! best (+ best 1)) (< best 10)))))")))
  (assert-no-errors "a set! of a Number keeps the variable from being #f"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((best #f)) (set! best (car l)) (or (not best) (begin (for-each (lambda (x) (set! best (max best x))) l) (> best 3)))))")))
  (assert-no-errors "a set! of a Number in a loop keeps it"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((best #f)) (set! best (car l)) (when best (set! best (* best 2)) (+ best 1))))")))
  (assert-no-errors "a set! of a Number in a when keeps it"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((best #f)) (set! best (car l)) (when best (set! best (cdr best)) (+ best 1))))")))
  (assert-no-errors "a set! of an Any keeps it"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((best #f)) (set! best (car l)) (when best (set! best (* best 2)) (set! best #f) (+ best 1))))")))
  (assert-has-type-error "a later set! of #f ends it" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((best #f)) (set! best (car l)) (and best (begin (let ((best 1)) (set! best #f)) (< best 10)))))")))
  (assert-no-errors "a set! of an inner variable of the same name keeps it"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((best #f)) (set! best (car l)) (when (and (begin (set! best #f) #t) best) (+ best 1))))")))
  (assert-no-errors "a test after a set! in the same and narrows"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((best #f)) (set! best (car l)) (when best (when (not (begin (set! best #f) 1)) 1) (+ best 1))))")))
  (assert-has-type-error "a set! in a one-operand test ends the narrowing before it" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((best #f)) (set! best (car l)) (when best (when (eq? (begin (set! best #f) 1) 1) (+ best 1)))))")))
  (assert-has-type-error "a set! in a two-operand test ends the narrowing before it" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((best #f)) (set! best (car l)) (when best (when (zero? (begin (set! best #f) 0)) (+ best 1)))))")))
  (assert-has-type-error "a set! in a one-operand test ends the narrowing in its branch" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((best #f)) (set! best (car l)) (when best (when (begin (set! best #f) 1) (+ best 1)))))")))
  (assert-has-type-error "a set! in a test with no variable ends the narrowing in its branch" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f l) (let ((best #f)) (set! best (car l)) (when best (if (and (begin (set! best #f) #t) (null? l)) 0 (+ best 1)))))")))
  (assert-has-type-error "a set! in a false and ends the narrowing" '+
    (get-type-errors result)))

;; A branch that cannot run reports nothing, and gives its if no type
(let ((result (check-source-types
               "(define (f) (let ((x #f)) (if x (+ x 1) 0)))")))
  (assert-no-errors "a branch under a test known to be #f"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f xs) (let ((a #f) (b 0)) (for-each (lambda (x) (cond ((not a) (set! a x)) ((< x a) (set! b a) (set! a x)))) xs) (+ b 1)))")))
  (assert-no-errors "a copy made in a branch no first pass reaches"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (let ((x #f)) (+ 1 (if x x 0))))")))
  (assert-no-errors "an if whose other branch cannot run"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f c) (let ((x #f)) (+ 1 (if c x 0))))")))
  (assert-has-type-error "an if neither of whose uses is dead" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f x) (let ((v #f) (n 0)) (set! v x) (when (number? v) (set! n v)) (string-length n)))")))
  (assert-no-errors "a predicate keeps an Any as Any"
    (get-type-errors result)))

(for-each
 (lambda (source)
   (assert-true (string-append source " does not crash the type pass")
     (not (crashes? source))))
 '("(case)" "(case 1 2)" "(if (not) 1 2)" "(do () (#t) 1 . 2)" "(define (f) () 1)"
   "(case 1 (2 3) . 4)" "(let 5 1)"))

(assert-true "a named let missing its name's binding list does not crash the type pass"
  (not (crashes? "(let rec loop ((l 1)) l)")))

;; Each nested let used to double the work (0.6 s at depth 15, 2.2 s at 22)
(let* ((depth 60)
       (source (let nest ((i 0))
                 (if (= i depth)
                     "0"
                     (let ((v (string-append "v" (number->string i))))
                       (string-append "(let ((" v " 0)) (set! " v " 1) " (nest (+ i 1)) ")"))))))
  (assert-no-errors "sixty nested lets that each set! their variable are checked in linear time"
    (get-type-errors (check-source-types source))))

;; ===================================================================
;; Test Group: let-values binds its formals (HC-86)
;; ===================================================================
(display "Test group: let-values") (newline)

;; From the HC-85 reviewer: a dotted formals list raised in length.
(let ((result (check-source-types
               "(define (f) (let-values (((a . b) (values 1 2))) a))")))
  (assert-no-errors "let-values with dotted formals is accepted"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (let-values ((all (values 1 2))) all))")))
  (assert-no-errors "let-values with a bare symbol formal is accepted"
    (get-type-errors result)))

;; A formal shadows a builtin of the same name, in each formals shape.
(let ((result (check-source-types
               "(define (f) (let-values (((length) (values 5))) (+ length 1)))")))
  (assert-no-errors "a let-values formal shadows a builtin"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (let-values (((a . length) (values 5 6))) (+ length 1)))")))
  (assert-no-errors "a dotted let-values rest formal shadows a builtin"
    (get-type-errors result)))

;; The body is still checked, and so is each init.
(let ((result (check-source-types
               "(define (f) (let-values (((a b) (values 1 2))) (string-length a)))")))
  (assert-no-errors "a let-values formal is Any in the body"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (let-values (((a) (values 1))) (string-length 5)))")))
  (assert-has-type-error "a let-values body is checked" 'string-length
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (let-values (((a) (string-length 5))) a))")))
  (assert-has-type-error "a let-values init is checked" 'string-length
    (get-type-errors result)))

;; let-values inits see the outer scope; let*-values inits see earlier formals.
(let ((result (check-source-types
               "(define (f) (let-values (((length) (values 1)) ((b) (+ length 1))) b))")))
  (assert-has-type-error "a let-values init sees the outer binding" '+
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (let*-values (((length) (values 1)) ((b) (+ length 1))) b))")))
  (assert-no-errors "a let*-values init sees an earlier formal"
    (get-type-errors result)))

;; Pass 1 scans only functions with parameters, so these take one.
(let ((result (check-source-types
               "(define (f z) (let-values (((a . b) (values 1 2))) a))")))
  (assert-no-errors "pass 1: let-values with dotted formals is accepted"
    (get-constraint-errors result)))

(let ((result (check-source-types
               "(define (f x) (let-values (((x) (values \"s\"))) (string-length x)) (+ x 1))")))
  (assert-no-errors "pass 1: a let-values formal shadows a parameter in the body"
    (get-constraint-errors result)))

(let ((result (check-source-types
               "(define (f x) (let-values (((y) (string-length x))) y) (+ x 1))")))
  (assert-error-count "pass 1: a let-values init constrains a parameter" 1
    (get-constraint-errors result)))

(let ((result (check-source-types
               "(define (f x) (let-values (((x) (values 1)) ((n) (string-length x))) n) (+ x 1))")))
  (assert-error-count "pass 1: let-values formals do not shadow sibling inits" 1
    (get-constraint-errors result)))

(let ((result (check-source-types
               "(define (f x) (let*-values (((x) (values \"s\")) ((n) (string-length x))) n) (+ x 1))")))
  (assert-no-errors "pass 1: a let*-values formal shadows later inits"
    (get-constraint-errors result)))

;; case-lambda clauses bind their formals like lambda, dotted included.
(let ((result (check-source-types
               "(define f (case-lambda ((a . b) a)))")))
  (assert-no-errors "case-lambda with dotted formals is accepted"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define f (case-lambda ((length) (+ length 1)) (rest (string-length 5))))")))
  (assert-error-count "case-lambda clause formals shadow and bodies are checked" 1
    (get-type-errors result)))

;; Syntax-check rejects malformed clauses; the type pass skips them alone.
(let ((result (check-source-types
               "(define f (case-lambda 5 ((a) . 1) ((b) (string-length 5))))")))
  (assert-error-count "case-lambda skips a malformed clause" 1
    (get-type-errors result)))

;; ===================================================================
;; Test Group: a rest formal makes a lambda variadic (HC-93)
;; ===================================================================
(display "Test group: lambda rest formals") (newline)

;; From the HC-86 reviewer: the rest formal counted as a required one.
(let ((result (check-source-types
               "(define (f) (call-with-values (lambda () (values 1 2)) (lambda (a . b) a)))")))
  (assert-no-errors "a dotted lambda needs only its fixed formals"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (call-with-values (lambda () (values 1 2)) (lambda args args)))")))
  (assert-no-errors "a bare-symbol lambda takes any count"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (call-with-values (lambda () (values 1 2)) (lambda (a b . c) a)))")))
  (assert-has-type-error "a dotted lambda needing two fixed formals is not a (-> Any Any)"
    'call-with-values (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (call-with-values (lambda () (values 1 2)) (lambda (a b) a)))")))
  (assert-has-type-error "a fixed lambda of two is not a (-> Any Any)"
    'call-with-values (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (call-with-values (lambda () (values 1 2)) (lambda () 1)))")))
  (assert-has-type-error "a fixed lambda of none is not a (-> Any Any)"
    'call-with-values (get-type-errors result)))

;; From the HC-93 reviewer: a type-var callback slot accepts any return,
;; for a dotted lambda as for a fixed one.
(let ((result (check-source-types
               "(define (f lst) (for-each (lambda (x . r) (+ x 1)) lst))")))
  (assert-no-errors "a dotted lambda fits a for-each callback"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f lst) (filter (lambda (x . r) (memq x lst)) lst))")))
  (assert-no-errors "a dotted lambda fits a filter callback"
    (get-type-errors result)))

;; dynamic-wind discards a thunk's value, and a fixed lambda's is waived
;; there too, so a bare-symbol thunk passes (HC-93 second review).
(let ((result (check-source-types
               "(define (f) (dynamic-wind (lambda r 1) (lambda () 1) (lambda _ #t)))")))
  (assert-no-errors "a bare-symbol lambda fits a thunk slot whatever it returns"
    (get-type-errors result)))

(let ((result (check-source-types
               "(define (f) (dynamic-wind (lambda (a . r) 1) (lambda () 1) (lambda () 1)))")))
  (assert-has-type-error "a dotted lambda needing one formal is not a thunk"
    'dynamic-wind (get-type-errors result)))

(assert-true "a variadic fn with min arity 1 is a one-param fn"
  (subtype? (make-type-fn-variadic type:any type:any 1)
            (make-type-fn (list type:any) type:any)))

(assert-true "a variadic fn whose params fit but return does not is not a subtype"
  (not (subtype? (make-type-fn-variadic type:any type:number 0)
                 (make-type-fn (list type:any) type:string))))

(assert-true "a variadic fn with min arity 2 is not a one-param fn"
  (not (subtype? (make-type-fn-variadic type:any type:any 2)
                 (make-type-fn (list type:any) type:any))))
;; type=? ignored the least argument count, so a union kept only the first of
;; two rest lambdas and the verdict followed the branch order (HC-137).
(for-each
 (lambda (source)
   (assert-has-type-error (string-append "a rest lambda needing two stays in a union: " source)
     'apply (get-type-errors (check-source-types source))))
 '("(define (f c) (apply (if c (lambda (a . r) a) (lambda (a b . r) a)) (list 1)))"
   "(define (f c) (apply (if c (lambda (a b . r) a) (lambda (a . r) a)) (list 1)))"
   "(define (f c) (let ((g (lambda (a . r) a))) (when c (set! g (lambda (a b . r) a))) (apply g (list 1))))"))

(assert-no-errors "two rest lambdas that both take one argument fit"
  (get-type-errors
   (check-source-types
    "(define (f c) (apply (if c (lambda (a . r) a) (lambda r r)) (list 1)))")))

;; The rest lambda of each source against a callback slot of the user's own
;; signatures file (HC-137).
(define (slot-errors slot callback)
  (get-type-errors
   (check-source-types (string-append "(define (f) (each " callback "))")
                       (parse-type-signature `(each . (-> ,slot Any))))))

(define (assert-fits slot callback)
  (assert-no-errors (string-append callback " fits " (type->string (parse-type-sexpr slot)))
    (slot-errors slot callback)))

(define (assert-misfits slot callback)
  (assert-has-type-error
   (string-append callback " does not fit " (type->string (parse-type-sexpr slot)))
   'each (slot-errors slot callback)))

(assert-fits '(-> Number Any) "(lambda args (car args))")
(assert-fits '(-> Number Any) "(lambda (x . r) 1)")
(assert-fits '(-> String Number Any) "(lambda (x . r) 1)")
(assert-fits '(-> String Number Any) "(lambda (x y . r) 1)")
(assert-fits '(-> (List A) Any) "(lambda args (car args))")
(assert-misfits '(-> Number Any) "(lambda (x y . r) 1)")
(assert-misfits '(-> Number String) "(lambda args 1)")

;; + takes numbers: it fits a slot that passes them or whose argument type is
;; unknown, and no slot that may pass something else.
(assert-fits '(-> Number Number Any) "+")
(assert-fits '(-> Any Any) "+")
(assert-misfits '(-> String Any) "+")
(assert-misfits '(-> Number String Any) "+")
(assert-misfits '(-> (U Number String) Any) "+")

;; A slot that passes any number of arguments.
(assert-fits '(->* Any Any) "(lambda args 1)")
(assert-fits '(->* Number Any) "(lambda args (car args))")
(assert-fits '(->* Any Any) "+")
(assert-misfits '(->* Any Any) "(lambda (a . r) a)")
(assert-misfits '(->* Any Any) "(lambda (a b . r) a)")
(assert-misfits '(->* String Any) "+")
(assert-misfits '(->* Any String) "(lambda args 1)")

(assert-equal "a variadic type shows the arguments it needs"
  '("(->* Any Any)" "(->* Any Any, 1+ arguments)")
  (map (lambda (n) (type->string (make-type-fn-variadic type:any type:any n))) '(0 1)))

(assert-equal "variadic types are equal when parameter, return and least count are"
  '(#t #f #f #f)
  (map (lambda (t) (type=? t (make-type-fn-variadic type:number type:any 1)))
       (list (make-type-fn-variadic type:number type:any 1)
             (make-type-fn-variadic type:string type:any 1)
             (make-type-fn-variadic type:number type:string 1)
             (make-type-fn-variadic type:number type:any 0))))

;; HC-144: the datums of a case clause are data to Pass 1, and its bodies are code.
(for-each
  (lambda (clause)
    (assert-no-errors (string-append "pass 1: case clause " clause " constrains nothing")
      (get-constraint-errors
        (check-source-types
          (string-append "(define (f x) (case (string-length x) " clause " (else 2)))")))))
  '("(((a . b)) 1)" "((a . b) 1)" "(((if)) 1)" "(((car x)) 1)" "(car x)"))
(for-each
  (lambda (body)
    (assert-error-count (string-append "pass 1: " body " constrains x") 1
      (get-constraint-errors
        (check-source-types (string-append "(define (f x) (+ x 1) " body ")")))))
  '("(case (string-length x) ((1) 2))" "(case 1 ((1) 2 (string-length x)))"
    "(case 1 ((1) 2) (else (string-length x)))"))

;; ===================================================================
;; Summary
;; ===================================================================
(newline)
(display "Results: ")
(display pass-count) (display " passed, ")
(display fail-count) (display " failed")
(newline)

(when (> fail-count 0)
  (exit 1))
