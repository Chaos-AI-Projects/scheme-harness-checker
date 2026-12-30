;; test-procedures.ss
;; Splitting a program into its procedures, and storing them in the graph
;; memory. No Ollama required.

(import (chezscheme)
        (scheme-agent procedures)
        (scheme-agent graph-store)
        (scheme-agent sqlite)
        (scheme-agent tools scheme-eval)
        (tests test-utils))

(display "=== scheme-agent procedure tests ===\n\n")

(define (names code) (map found-procedure-name (program-procedures code)))
;; The code found for the procedure name in a program.
(define (code-of name code)
  (found-procedure-code
   (find (lambda (p) (string=? (found-procedure-name p) name)) (program-procedures code))))
(define (header-of code) (found-procedure-header (car (program-procedures code))))
(define (comment-of code) (found-procedure-comment (car (reverse (program-procedures code)))))

(display "Test 1: which definitions are procedures\n")
(assert-equal "both ways to write one, in order"
              (names "(define (f x) x)\n(define g (lambda (x y) y))\n(define h (case-lambda ((a) a) ((a b) b)))")
              '("f" "g" "h"))
(assert-equal "a value is not one, nor is an expression" (names "(define n 3) (display n) (+ n 1)") '())
(assert-equal "nor is one inside another" (names "(define (f x) (define (inner y) y) (inner x))") '("f"))
(assert-equal "an empty program has none" (names "; nothing\n") '())
(assert-equal "a header lists the arguments" (header-of "(define (f x . rest) x)") "(f x . rest)")
(assert-equal "of a lambda too" (header-of "(define f (lambda (x y) y))") "(f x y)")
(assert-equal "or its one list" (header-of "(define f (lambda xs xs))") "(f . xs)")
(assert-equal "and every case" (header-of "(define f (case-lambda ((a) a) ((a b) b)))") "(f a) or (f a b)")

(display "\nTest 2: a procedure takes what it needs along\n")
(define program
  "(define base 10)
(define unused 99)
;; Doubles.
(define (twice x) (* 2 x)) ; easy
(define (scale x)
  ;; by base
  (* base (twice x)))
(define (alone x) 'twice)
(display (scale 4))")
(assert-equal "its definition alone, as written, when that is all" (code-of "twice" program) "(define (twice x) (* 2 x))")
(assert-equal "its helpers and constants first, in program order"
              (code-of "scale" program)
              "(define base 10)\n(define (twice x) (* 2 x))\n(define (scale x)\n  ;; by base\n  (* base (twice x)))")
(assert-equal "a quoted name is not a need" (code-of "alone" program) "(define (alone x) 'twice)")
(assert-equal "nor is a longer quoted one" (code-of "f" "(define (a) 1) (define (f) (quote (a a)))") "(define (f) (quote (a a)))")
(assert-equal "a helper's helper comes too"
              (code-of "c" "(define (a) 1) (define (b) (a)) (define (c) (b))")
              "(define (a) 1)\n(define (b) (a))\n(define (c) (b))")
(assert-equal "one that calls itself comes once" (code-of "f" "(define (f x) (f x))") "(define (f x) (f x))")
(assert-equal "two that call each other bring each other"
              (code-of "b" "(define (a) (b)) (define (b) (a))") "(define (a) (b))\n(define (b) (a))")
(assert-equal "a name in a quasiquote's hole is a need"
              (code-of "f" "(define k 1) (define (f) `(a ,k))") "(define k 1)\n(define (f) `(a ,k))")

(display "\nTest 3: a procedure that needs state another part sets up is left out\n")
(assert-equal "set by an expression" (names "(define v (make-vector 3 0)) (vector-set! v 0 5) (define (f i) (vector-ref v i)) (define (g) 1)") '("g"))
(assert-equal "or filled" (names "(define v (make-vector 3 0)) (vector-fill! v 5) (define (f i) (vector-ref v i))") '())
(assert-equal "or by a procedure it does not call"
              (names "(define n 0) (define (init) (set! n 5)) (define (f) n) (init)") '("init"))
(assert-equal "one that alone sets it is kept"
              (names "(define memo (make-vector 9 0)) (define (f i) (vector-set! memo i 1) (vector-ref memo i)) (f 1)") '("f"))
(assert-equal "a quoted form sets nothing" (names "(define n 0) (define (f) n) (display '(set! n 5))") '("f"))

(define (left-out? name code) (not (member name (names code))))
(define table "(define table (make-vector 4 0)) (define (at i) (vector-ref table i)) ")
(assert-true "a vector inside the value"
             (left-out? "cell" "(define grid (vector (make-vector 2 0) (make-vector 2 0))) (vector-set! (vector-ref grid 1) 0 7) (define (cell r c) (vector-ref (vector-ref grid r) c))"))
(assert-true "a vector a procedure fills through its argument"
             (left-out? "at" (string-append table "(define (fill! v i) (if (< i 4) (begin (vector-set! v i i) (fill! v (+ i 1))) v)) (fill! table 0)")))
(assert-true "or fills for another value"
             (left-out? "at" (string-append table "(define (fill! v) (vector-fill! v 1) v) (define filled (fill! table))")))
(assert-true "a vector under a local name" (left-out? "at" (string-append table "(let ((v table)) (vector-set! v 0 5))")))
(assert-true "a vector built by a procedure"
             (left-out? "at" "(define (make) (list->vector '(1 2))) (define table (make)) (define (at i) (vector-ref table i)) (let ((v table)) (vector-set! v 0 5))"))
(assert-true "a vector written out" (left-out? "at" "(define table '(#(1 2))) (define (at i) (vector-ref (car table) i)) (vector-set! (car table) 0 5)"))
(assert-true "a setter it calls too, when the program calls it first"
             (left-out? "f" "(define t (make-vector 3 0)) (define (put i x) (vector-set! t i x)) (put 0 5) (define (f i) (if (< i 0) (put 0 1) (vector-ref t i)))"))
(assert-true "a variable that a value keeps to itself"
             (left-out? "g" "(define next (let ((n 0)) (lambda () (set! n (+ n 1)) n))) (next) (define (g) (next))"))
(assert-true "a vector the procedure hands out"
             (left-out? "row" "(define grid (vector (make-vector 2 0) (make-vector 2 0))) (define (row r) (vector-ref grid r)) (vector-set! (row 1) 0 7)"))
(assert-equal "what never changes keeps its procedures, though a vector elsewhere does"
              (names "(define size 3) (define names '(a b)) (define (f) (list size names)) (define v (make-vector size 0)) (vector-set! v 0 (f))") '("f"))
(assert-equal "so does a vector that is only read" (names (string-append table "(define (local) (let ((v (make-vector 1 0))) (vector-set! v 0 1) v)) (at 0)")) '("at" "local"))
(assert-equal "one that other procedures call keeps its own state"
              (names "(define memo (make-vector 9 0)) (define (f i) (vector-set! memo i 1) (vector-ref memo i)) (define (g) (f 1)) (g)") '("f" "g"))

(display "\nTest 4: the comment above a procedure\n")
(assert-equal "its lines are joined" (comment-of ";; First k\n;;; items.\n(define (f) 1)") "First k items.")
(assert-equal "one with a blank line below is not its own" (comment-of "; Tools.\n\n(define (f) 1)") "")
(assert-equal "only the block that touches it" (comment-of "; Tools.\n\n; One.\n(define (f) 1)") "One.")
(assert-equal "the end of the line before is not either" (comment-of "(define a 1) ; a\n(define (f) 1)") "")
(assert-equal "one on the line below another form is its own" (comment-of "(define a 1)\n; One.\n(define (f) 1)") "One.")
(assert-equal "a semicolon needs no space after it" (comment-of ";One.\n(define (f) 1)") "One.")
(for-each
 (lambda (end)
   (let ((code (string-append "(define a 1) ; a" end "; One" end "; two." end "(define (f) 1)")))
     (assert-equal "every line end the reader knows ends a comment" (comment-of code) "One two.")
     (assert-equal "and the code starts after it" (code-of "f" code) "(define (f) 1)")
     (assert-equal "a blank line parts two comments" (comment-of (string-append "; One" end end "; Two" end "(define (f) 1)")) "Two")))
 (list "\n" "\r" "\r\n" "\x85;" "\x2028;"))
(assert-equal "none is empty" (comment-of "(define (f) 1)") "")
(assert-equal "a block comment stays with the code" (code-of "f" "#| old |# (define (f) 1)") "#| old |# (define (f) 1)")

(display "\nTest 5: the description\n")
(define (stored code task graded?)
  (let* ((g (make-graph-store ":memory:"))
         (ids (store-program-procedures! g code task graded? sandbox-evaluate)))
    (map (lambda (id) (graph-store-get g id)) ids)))
(define (description code task) (graph-node-description (car (reverse (stored code task #t)))))
(define take-k "; First k items.\n(define (take-k k xs) (if (= k 0) '() (cons (car xs) (take-k (- k 1) (cdr xs)))))\n")
(assert-equal "arguments, comment, the task's first sentence, a call"
              (description (string-append take-k "(display (take-k 2 '(1 2 3)))")
                           "Return the first items\nof a list. Print them.")
              "(take-k k xs)\nFirst k items.\nWritten for: Return the first items of a list.\nExample: (take-k 2 '(1 2 3)) => (1 2)")
(assert-equal "a result is written as data" (description "(define (f) \"a b\") (f)" "T") "(f)\nWritten for: T\nExample: (f) => \"a b\"")
(assert-equal "no comment, no task and no call leave the header" (description "(define (f) 1)" " ") "(f)")
(assert-equal "a call that uses the program's names is passed over"
              (description "(define xs '(1 2)) (define (f l) (car l)) (f xs) (f '(7))" "")
              "(f l)\nExample: (f '(7)) => 7")
(assert-equal "so is one in a let, one that fails and one with no value"
              (description "(define (f l) (if (null? l) (if #f #f) (car l))) (let ((y '(1))) (f y)) (f 5) (f '()) (f '(8))" "")
              "(f l)\nExample: (f '(8)) => 8")
(assert-equal "a call inside a value is read" (description "(define (f) 3) (define n (+ 1 (f)))" "") "(f)\nExample: (f) => 3")
(assert-equal "what a call prints is no value of it"
              (with-output-to-string (lambda () (description "(define (f) (display \"noise\") 3) (f)" "")))
              "")
(assert-equal "nor is a procedure a value to show" (description "(define (f) (lambda () 1)) (f)" "") "(f)")
(assert-equal "a call that never ends is given up" (description "(define (f n) (f n)) (f 1)" "") "(f n)")
;; dag of n shares every tail, so it is small in memory and 2^n long in text.
(define dag "(define (dag n) (if (<= n 0) '() (let ((x (dag (- n 1)))) (cons x x)))) ")
(assert-equal "a value whose text would never end is given up" (sandbox-evaluate (string-append dag "(dag 60)")) #f)
(assert-equal "so the example is left out" (description (string-append dag "(length (dag 60))") "") "(dag n)")
(assert-equal "the text of a value may take 1,000 characters"
              (string-length (sandbox-evaluate "(make-string 998 #\\a)")) 1000)
(assert-equal "and no more" (sandbox-evaluate "(make-string 999 #\\a)") #f)
(assert-equal "or a name of 1000" (string-length (or (sandbox-evaluate (string-append "'" (make-string 1000 #\a))) "")) 1000)
(assert-equal "one with parts that fits is written" (sandbox-evaluate "(vector 1 '(\"a\" . b))") "#(1 (\"a\" . b))")
;; A pair counts as one character, a vector as one and its elements' pairs.
(for-each
 (lambda (make n)
   (define (value n) (sandbox-evaluate (string-append "(" make " (make-string " (number->string n) " #\\a) '())")))
   (assert-true "the parts of a pair or vector count up to the limit" (value n))
   (assert-equal "and not past it" (value (+ n 1)) #f))
 '("cons" "vector") '(995 991))
(assert-equal "nothing fits once the room is used up" (sandbox-evaluate "(cons (make-string 997 #\\a) '())") #f)
(assert-equal "a call too long to show is passed over"
              (description (string-append "(define (f s) 1) (f \"" (make-string 200 #\a) "\") (f \"b\")") "")
              "(f s)\nExample: (f \"b\") => 1")
;; A call of f that is n characters long.
(define (call-of n) (string-append "(f \"" (make-string (- n 6) #\a) "\")"))
(define (with-call call) (string-append "(define (f s) 1) " call))
(assert-equal "a call and its value may take 110 characters"
              (description (with-call (call-of 105)) "")
              (string-append "(f s)\nExample: " (call-of 105) " => 1"))
(assert-equal "and no more" (description (with-call (call-of 106)) "") "(f s)")
(let ((runs 0))
  (define (store! call)
    (store-program-procedures! (make-graph-store ":memory:") (with-call call) "T" #t
                               (lambda (code) (set! runs (+ runs 1)) "1")))
  (store! (call-of 110))
  (assert-equal "a call that leaves no room for a value is not run" runs 0)
  (store! (call-of 109))
  (assert-equal "a shorter one is" runs 1))
(define (after-failures n)
  (description (string-append "(define (f l) (car l)) " (apply string-append (make-list n "(f 5) ")) "(f '(8))") ""))
(assert-equal "the fifth call is still tried" (after-failures 4) "(f l)\nExample: (f '(8)) => 8")
(assert-equal "the sixth is not" (after-failures 5) "(f l)")
(assert-equal "a long comment keeps its first 110 characters"
              (description (string-append "; b" (make-string 900 #\c) "\n(define (f) 1)") "")
              (string-append "(f)\nb" (make-string 109 #\c)))
(assert-true "three descriptions fit 1,500 characters, whatever the parts hold"
             (<= (string-length
                  (description (string-append "; " (make-string 900 #\c) "\n(define (f " (make-string 900 #\a) ") 1) (f 2)")
                               (make-string 900 #\t)))
                 procedure-description-limit 500))
(assert-equal "a long comment does not push out the task and the call"
              (let ((d (description (string-append "; " (make-string 900 #\c) "\n(define (f x) 1) (f 2)") "Do it.")))
                (and (string-contains d "Written for: Do it.\nExample: (f 2) => 1") #t))
              #t)
(assert-equal "a question is a sentence" (description "(define (f) 1)" "Which one? This.") "(f)\nWritten for: Which one?")
(assert-equal "a point inside a number ends none" (description "(define (f) 1)" "Round 3.14 down! Now.") "(f)\nWritten for: Round 3.14 down!")
(assert-equal "a blank line ends one" (description "(define (f) 1)" "Sum a list\n\nExamples") "(f)\nWritten for: Sum a list")

(display "\nTest 6: storing a program\n")
(let ((nodes (stored program "Scale it." #f)))
  (assert-equal "every procedure is a node" (map graph-node-kind nodes) '("procedure" "procedure" "procedure"))
  (assert-equal "with its code" (graph-node-body (car nodes)) "(define (twice x) (* 2 x))")
  (assert-equal "and what is known of it" (graph-node-label (car nodes)) "procedure, ran, not proven correct"))
(let ((g (make-graph-store ":memory:")))
  (define (store! code graded?) (store-program-procedures! g code "T" graded? sandbox-evaluate))
  (assert-equal "the ids come in program order" (store! "(define (f) 1) (define (g) (f))" #t) '(1 2))
  (assert-equal "the same program again adds nothing" (store! "(define (f)  1)\n(define (g) (f))" #t) '(1 2))
  (assert-equal "nor is it graded less" (graph-node-label (graph-store-get g 1)) "procedure, graded correct")
  (assert-equal "a changed helper replaces both" (store! "(define (f) 2) (define (g) (f))" #t) '(3 4))
  (assert-equal "which are the ones that count" (graph-store-procedures g) '(3 4))
  (graph-store-add-edge! g (graph-store-add-node! g "note" "g is wrong") 4 "revises" 1.0)
  (assert-equal "a corrected one is not stored again" (store! "(define (f) 2) (define (g) (f))" #t) '(3)))

(display "\nTest 7: stored procedures in front of a program\n")
(define h-and-f "(define (h x) (* 2 x))\n(define (f x) (h x))")
(define (whole loaded code) (with-procedures loaded code))
(define (value-of loaded code) (sandbox-evaluate (whole loaded code)))
(assert-equal "none leave the program as it is" (whole '() "(f 1) ; so") "(f 1) ; so")
(assert-equal "each comes first, on a line per definition, its helpers under its own name"
              (whole (list (cons "f" h-and-f)) "; Mine.\n(f 1)")
              "(define (f:h x) (* 2 x))\n(define (f x) (f:h x))\n; Mine.\n(f 1)")
(assert-equal "the program's own helper of that name is another"
              (value-of (list (cons "f" h-and-f)) "(define (h x) 7) (list (f 3) (h 3))") "(6 7)")
(assert-equal "so are the helpers of two stored ones"
              (value-of (list (cons "f" h-and-f) (cons "g" "(define (h x) 1)\n(define (g x) (h x))")) "(list (f 3) (g 3))") "(6 1)")
(assert-equal "one that brings an older copy of another keeps it to itself"
              (value-of (list (cons "f" "(define (f x) 'new)") (cons "g" "(define (f x) 'old)\n(define (g x) (f x))")) "(list (f 1) (g 1))")
              "(new old)")
(assert-equal "a helper that hides a built-in hides it from nobody else"
              (value-of (list (cons "f" "(define (reverse x) 5)\n(define (f x) (reverse x))")) "(cons (f '(1 2)) (reverse '(1 2)))")
              "(5 2 1)")
(assert-equal "a constant and a lambda are renamed too"
              (whole (list (cons "f" "(define k 1)\n(define h (lambda (x) k))\n(define f (lambda (x . k) (h x)))")) "(f 1)")
              "(define f:k 1)\n(define f:h (lambda (x) f:k))\n(define f (lambda (x . f:k) (f:h x)))\n(f 1)")
(assert-equal "data that spells a helper's name stays"
              (value-of (list (cons "f" "(define (h) 1)\n(define (f x) (list 'h '(h) \"h\" (case x ((h) (h)) (else 2))))")) "(f 'h)")
              "(h (h) \"h\" 1)")

(display "\nTest 7b: two stored procedures that keep the same data\n")
;; The procedures of a program as with-procedures takes them, and the first
;; two of them that share data which this or that program changes.
(define (loaded-from code)
  (map (lambda (p) (cons (found-procedure-name p) (found-procedure-code p))) (program-procedures code)))
(define shared
  (case-lambda ((stored) (shared stored ""))
               ((stored program) (sharing-procedures (loaded-from stored) program))))
(define get-put "(define t (make-vector 5 0)) (define (put! i v) (vector-set! t i v)) (define (get i) (vector-ref t i))")
(assert-equal "a variable one of them sets"
              (shared "(define stack '()) (define (push! x) (set! stack (cons x stack)) x) (define (peek) (car stack))")
              '("push!" "peek"))
(assert-equal "whichever comes first"
              (shared "(define stack '()) (define (peek) (car stack)) (define (push! x) (set! stack (cons x stack)) x)")
              '("peek" "push!"))
(assert-equal "a vector one of them fills" (shared get-put) '("put!" "get"))
(assert-equal "in either order"
              (sharing-procedures (reverse (loaded-from get-put)) "") '("get" "put!"))
(assert-equal "past one that shares nothing"
              (shared (string-append "(define (one) 1) " get-put " (define (two) 2)")) '("put!" "get"))
(define rows "(define t (vector 1 2)) (define (row) t) (define (at i) (vector-ref t i))")
(assert-equal "a vector the program changes" (shared rows "(vector-set! (row) 0 5)") '("row" "at"))
(assert-equal "or fills" (shared rows "(vector-fill! (row) 5)") '("row" "at"))
(assert-equal "or hands to a third one that changes it"
              (sharing-procedures (append (loaded-from rows) (list (cons "put-first!" "(define (put-first! v x) (vector-set! v 0 x) v)")))
                                  "(put-first! (row) 9) (at 0)")
              '("row" "at"))
(assert-equal "one nothing changes may be there twice" (shared rows "(at 1)") #f)
(assert-equal "as may a number" (shared (string-append "(define k 1) (define (a v) (vector-set! v 0 k)) (define (b) k)")) #f)
(define leaves "(define nil (list 'nil)) (define (leaf) nil) (define (leaf? t) (eq? t nil))")
(assert-equal "a constant both bring is there once, so it is the same object"
              (whole (loaded-from leaves) "(leaf? (leaf))")
              "(define leaf:nil (list 'nil))\n(define (leaf) leaf:nil)\n(define (leaf? t) (eq? t leaf:nil))\n(leaf? (leaf))")
(assert-equal "and nothing refuses it" (list (shared leaves "(leaf? (leaf))") (value-of (loaded-from leaves) "(leaf? (leaf))")) '(#f "#t"))
(assert-equal "a third one finds it past one that brings another"
              (whole (list (cons "a" "(define k 1)\n(define (a) k)") (cons "b" "(define k 2)\n(define (b) k)")
                           (cons "c" "(define k 1)\n(define j 2)\n(define (c) (+ j k))")) "")
              "(define a:k 1)\n(define (a) a:k)\n(define b:k 2)\n(define (b) b:k)\n(define c:j 2)\n(define (c) (+ c:j a:k))\n")
(assert-equal "a helper procedure is there for each"
              (whole (list (cons "a" "(define (h) 1)\n(define (a) (h))") (cons "b" "(define (h) 1)\n(define (b) (h))")) "")
              "(define (a:h) 1)\n(define (a) (a:h))\n(define (b:h) 1)\n(define (b) (b:h))\n")
(assert-equal "a constant made from another is not there once, so it is refused"
              (shared "(define a (list 1)) (define b (cons 2 a)) (define (f) b) (define (g x) (eq? x b))") '("f" "g"))
(let ((twins "(define f:nil (list 'nil))\n(define nil (list 'nil))\n"))
  (assert-equal "so are two constants of one procedure that cannot be told apart"
                (sharing-procedures (list (cons "a" (string-append twins "(define (a) (list f:nil nil))"))
                                          (cons "b" (string-append twins "(define (b x) (list (eq? x f:nil) (eq? x nil)))"))) "")
                '("a" "b")))
(assert-equal "one procedure's own data is no matter" (shared "(define t (make-vector 5 0)) (define (put! i v) (vector-set! t i v))") #f)
(assert-equal "nor is different data of one name"
              (sharing-procedures (list (cons "a" "(define n 0)\n(define (a) (set! n (+ n 1)) n)") (cons "b" "(define n 5)\n(define (b) (set! n (+ n 1)) n)")) "")
              #f)
(assert-equal "nor is equal data whose names only end alike"
              (sharing-procedures (list (cons "a" "(define an 0)\n(define (a) (set! an (+ an 1)) an)") (cons "b" "(define bn 0)\n(define (b) (set! bn (+ bn 1)) bn)")) "")
              #f)
(let* ((next "(define n 0)\n(define (next!) (set! n (+ n 1)) n)")
       (loaded (list (cons "next!" next)))
       (p (car (reverse (program-procedures (with-procedures loaded "(define (pair-up x) (cons (next!) x))"))))))
  (assert-equal "data that came by loading is known under its new name"
                (sharing-procedures (cons (cons "pair-up" (found-procedure-code p)) loaded) "") '("pair-up" "next!")))
(assert-equal "none and one share nothing" (list (sharing-procedures '() "") (sharing-procedures (list (cons "f" h-and-f)) "")) '(#f #f))

(display "\nTest 8: storing a program that called stored procedures\n")
(let ((g (make-graph-store ":memory:"))
      (loaded (list (cons "f" h-and-f))))
  (define (get id) (graph-store-get g id))
  (let ((ids (store-program-procedures! g "; Twice f.\n(define (g x) (f (f x)))\n(g 3)" "T" #f sandbox-evaluate loaded)))
    (assert-equal "only the program's own are stored" (map (lambda (id) (graph-node-description (get id))) ids)
                  '("(g x)\nTwice f.\nWritten for: T\nExample: (g 3) => 12"))
    (assert-equal "with what they need of the loaded ones" (graph-node-body (get (car ids)))
                  "(define (f:h x) (* 2 x))\n(define (f x) (f:h x))\n(define (g x) (f (f x)))")
    (assert-equal "so they load alone"
                  (value-of (list (cons "g" (graph-node-body (get (car ids))))) "(g 1)") "4")))

(display "\nTest 9: the procedures a program may call\n")
(let ((g (make-graph-store ":memory:")))
  (define (add! name code) (graph-store-add-procedure! g name code (string-append "(" name ")") #f))
  (define (correct! id) (graph-store-add-edge! g (graph-store-add-node! g "note" "wrong") id "revises" 1.0))
  (define (names) (map car (procedures-to-load g (graph-store-procedures g))))
  (let* ((f (add! "f" h-and-f))
         (user (add! "user" (whole (list (cons "f" h-and-f)) "(define (user x) (f x))")))
         ;; user, loaded in its turn.
         (deep (add! "deep" (whole (list (cons "user" (graph-node-body (graph-store-get g user)))) "(define (deep x) (user x))")))
         (h (add! "h" "(define (h x) (* 2 x))"))
         (other (add! "other" "(define (h x) (* 3 x))\n(define (f x) (h x))\n(define (other x) (f x))")))
    (assert-equal "name and code, in the order asked" (procedures-to-load g (list h f))
                  (list (cons "h" "(define (h x) (* 2 x))") (cons "f" h-and-f)))
    (assert-equal "all while none is corrected" (names) '("f" "user" "deep" "h" "other"))
    (correct! f)
    (assert-equal "one a note corrects takes along those that hold its code, under any name" (names) '("h" "other"))
    (assert-equal "though it is asked for by its id" (procedures-to-load g (list f user)) '())
    (let ((fixed (add! "f" "(define (h x) (* 4 x))\n(define (f x) (h x))")))
      (assert-equal "its fixed version may be called" (names) '("h" "other" "f")))
    (add! "f" "(define (f x) x)")
    (assert-equal "a version replaced since still counts as corrected" (names) '("h" "other" "f"))
    (add! "late" (string-append h-and-f "\n(define (late x) (f x))"))
    (assert-equal "so does one stored after the note" (names) '("h" "other" "f"))))

(test-exit)
