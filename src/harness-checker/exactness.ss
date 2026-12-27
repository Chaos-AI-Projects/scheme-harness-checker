;; exactness.ss
;; Which numbers may be floats? (HC-109)
;;
;; A numeric loop is well-founded only on exact numbers. (- 1e300 1) is
;; 1e300, a NaN fails every comparison, and 0.1 added ten times steps past
;; 1.0. So termination.ss trusts a numeric step or bound only when this
;; pass shows that no float can reach it.
;;
;; Every variable and every lambda result has one level for the whole
;; program, and levels only grow until nothing changes:
;;
;;   whole    an exact integer, or data that holds no other number
;;   ratio    an exact number that may be a fraction
;;   float    may be a float, may hold one, or cannot be followed
;;
;; A list or vector has the level of the largest value stored in it. Calls
;; are resolved with the call-site table of cfa.ss, so the two passes agree
;; on who calls whom. Anything unmodeled is a float, which fails closed.
;;
;; A lambda the program never calls is one its harness may call, with
;; arguments no pass has seen, so its formals start at float.
;;
;; (exact? x) lowers x to ratio where the test is known to hold.

(library (harness-checker exactness)
  (export analyze-exactness
          exactness-exact?)
  (import (rnrs)
          (harness-checker cfa))

  (define whole 0)
  (define ratio 1)
  (define float 2)

  ;; The level of one variable or result.
  (define-record-type cell (fields (mutable level)))

  (define-record-type exactness
    (fields level-of            ;; expr x env -> level
            scopes              ;; source form -> env inside it
            refine))            ;; env x guards -> env

  ;; Is expr an exact number wherever it is evaluated inside scope, a do
  ;; form, named let, lambda or define of the analysed program? guards are
  ;; the (test . known) pairs that hold there. An unknown scope is not.
  (define (exactness-exact? ex scope guards expr)
    (let ((env (hashtable-ref (exactness-scopes ex) scope #f)))
      (and env
           (< ((exactness-level-of ex) expr ((exactness-refine ex) env guards)) float))))

  ;; ---------------------------------------------------------------
  ;; Built-ins
  ;; ---------------------------------------------------------------

  ;; Results that are never a float, whatever the arguments.
  (define exact-result-names
    '(= < > <= >= zero? positive? negative? odd? even?
      number? integer? real? exact? inexact?
      number->string not boolean? pair? null? list? length
      symbol? symbol->string string->symbol char? char=? char<? char>?
      char<=? char>=? char-alphabetic? char-numeric? char-whitespace?
      char-upcase char-downcase char->integer integer->char string?
      string-length string-ref string=? string<? string>? string<=?
      string>=? substring string-append string->list list->string
      string-copy string-contains string-upcase string-downcase vector?
      vector-length display newline write format eq? eqv? equal?
      procedure? port? eof-object? void error assert
      ;; These raise on a float.
      fx+ fx-))

  ;; Results as high as the highest argument.
  (define joining-names
    '(+ - * add1 sub1 abs max min cons list vector cons* append values))

  ;; Integer results, unless an argument is a float.
  (define rounding-names
    '(quotient remainder modulo floor ceiling round truncate))

  ;; Results taken out of the argument at the given index; the others are
  ;; an index or a key, which the result never holds.
  (define readers
    '((car . 0) (cdr . 0) (caar . 0) (cadr . 0) (cdar . 0) (cddr . 0)
      (caaar . 0) (caadr . 0) (cadar . 0) (caddr . 0)
      (cdaar . 0) (cdadr . 0) (cddar . 0) (cdddr . 0)
      (list-ref . 0) (list-tail . 0) (vector-ref . 0)
      (member . 1) (memv . 1) (memq . 1) (assoc . 1) (assv . 1) (assq . 1)
      (reverse . 0) (list-copy . 0) (vector->list . 0) (list->vector . 0)
      (vector-copy . 0)))

  (define special-forms
    '(quote quasiquote lambda case-lambda define set! if when unless begin
      and or cond case let let* letrec letrec* let-values let*-values do
      define-record-type parameterize guard))

  (define (max* levels) (fold-left max whole levels))

  ;; The level of a literal, quoted structure included.
  (define (datum-level d)
    (cond
      ((pair? d) (max (datum-level (car d)) (datum-level (cdr d))))
      ((vector? d) (max* (map datum-level (vector->list d))))
      ((not (number? d)) whole)
      ((not (exact? d)) float)
      ((integer? d) whole)
      (else ratio)))

  (define (set!-names e)
    (cond
      ((or (not (pair? e)) (eq? (car e) 'quote)) '())
      ((and (eq? (car e) 'set!) (pair? (cdr e)))
       (cons (cadr e) (set!-names (cddr e))))
      (else (append (set!-names (car e)) (set!-names (cdr e))))))

  ;; ---------------------------------------------------------------
  ;; The analysis
  ;; ---------------------------------------------------------------

  ;; cfa: the cfa-analyze result for exprs.
  (define (analyze-exactness exprs cfa)
    (let ((cells (make-eq-hashtable))     ;; form -> alist of (name . cell)
          (scopes (make-eq-hashtable))
          (sources (make-eqv-hashtable))  ;; label -> lambda
          (heap (make-cell whole))        ;; what vector-set! stored
          (assigned (set!-names exprs))
          (changed #f))

      (define (raise! cell level)
        (when (> level (cell-level cell))
          (cell-level-set! cell level)
          (set! changed #t)))

      ;; The cell of the variable name that form binds.
      (define (cell-of form name)
        (let* ((known (hashtable-ref cells form '())) (c (assq name known)))
          (if c
              (cdr c)
              (let ((new (make-cell whole)))
                (hashtable-set! cells form (cons (cons name new) known))
                new))))
      ;; Two cells no variable can name.
      (define (result-cell source) (cell-of source #t))
      (define (accumulator-cell e) (cell-of e #f))

      ;; env: alist of (name cell . cap); a read is never above cap.
      (define (bind env form name) (cons (cons* name (cell-of form name) float) env))
      (define (bind-all env form names)
        (fold-left (lambda (env n) (bind env form n)) env names))
      (define (bound? env name) (and (assq name env) #t))
      (define (free-name? e env) (and (symbol? e) (not (bound? env e))))

      ;; A free name used as a value is a built-in or a tool. A call
      ;; through a variable that holds it is not followed, so it is float.
      (define (read-var env name)
        (let ((b (assq name env)))
          (cond
            (b (min (cell-level (cadr b)) (cddr b)))
            (else
             (when (memq name '(vector-set! vector-fill!)) (raise! heap float))
             float))))

      ;; env where test is known to be true, or known to be false.
      (define (refine env test known)
        (cond
          ((not (and (pair? test) (list? test) (symbol? (car test))
                     (not (bound? env (car test)))))
           env)
          ((and (eq? (car test) 'not) (= (length test) 2))
           (refine env (cadr test) (not known)))
          ((eq? (car test) (if known 'and 'or))
           (fold-left (lambda (env t) (refine env t known)) env (cdr test)))
          ((and (eq? (car test) (if known 'exact? 'inexact?))
                (= (length test) 2)
                (symbol? (cadr test))
                (bound? env (cadr test))
                (not (memq (cadr test) assigned)))
           (let ((b (assq (cadr test) env)))
             (cons (cons* (car b) (cadr b) ratio) env)))
          (else env)))

      (define (refine-all env guards)
        (fold-left (lambda (env g) (refine env (car g) (cdr g))) env guards))

      ;; --- lambdas ---
      (define (formal-names f)
        (cond ((symbol? f) (list f))
              ((pair? f) (append (formal-names (car f)) (formal-names (cdr f))))
              (else '())))

      (define (eval-lambda source formals body env)
        (let ((env (bind-all env source (formal-names formals))))
          (hashtable-set! scopes source env)
          (raise! (result-cell source) (eval-body body env))
          whole))

      (define (label-source label)
        (cfa-lambda-expr (hashtable-ref sources label #f)))

      (define (raise-formals! label levels rest-level)
        (let* ((l (hashtable-ref sources label #f))
               (source (cfa-lambda-expr l)))
          (let loop ((fs (cfa-lambda-formals l)) (levels levels))
            (cond
              ((pair? fs)
               (raise! (cell-of source (car fs))
                       (if (pair? levels) (car levels) rest-level))
               (loop (cdr fs) (if (pair? levels) (cdr levels) '())))
              ((cfa-lambda-rest l)
               => (lambda (r)
                    (raise! (cell-of source r) (max rest-level (max* levels)))))))))

      ;; Pass argument levels to every lambda the site can call and return
      ;; the highest result. levels go to a lambda the site calls itself,
      ;; and spread to every formal of one it calls by way of via, 'apply or
      ;; (hof . name). A lambda reached in any other way, such as through a
      ;; variable that holds map, may be given anything.
      (define (call-lambdas! site-expr levels via spread)
        (define (call! callee)
          (let ((label (car callee)))
            (cond
              ((memq (cdr callee) '(direct named-let cond-arrow))
               (raise-formals! label levels whole))
              ((equal? (cdr callee) via) (raise-formals! label '() spread))
              (else (raise-formals! label '() float)))
            (cell-level (result-cell (label-source label)))))
        ;; A site with an unresolved operator is a violation by itself.
        (let ((site (cfa-site-of cfa site-expr)))
          (if site (max* (map call! (cfa-site-callees site))) float)))

      ;; The result of calling the free name op on args at these levels.
      (define (builtin-level op levels)
        (define (arg i) (if (> (length levels) i) (list-ref levels i) float))
        (cond
          ((memq op exact-result-names) whole)
          ((memq op joining-names) (max* levels))
          ((memq op rounding-names) (if (= (max* levels) float) float whole))
          ((eq? op '/) (max ratio (max* levels)))
          ((eq? op 'inexact->exact) ratio)
          ;; (expt 2 1/2) is a float, and (expt 2 -1) a ratio.
          ((eq? op 'expt) (if (= (arg 1) whole) (max ratio (arg 0)) float))
          ;; Without a fill the vector holds 0.
          ((eq? op 'make-vector) (if (= (length levels) 1) whole (arg 1)))
          ((assq op readers) => (lambda (r) (max (cell-level heap) (arg (cdr r)))))
          (else float)))

      ;; A HOF or apply: the callback's result, given arguments at spread.
      (define (callback-level e callback env via spread)
        (let ((op (eval-expr callback env))
              (r (call-lambdas! e '() via spread)))
          (if (free-name? callback env)
              (builtin-level callback (list spread spread))
              (max op r))))

      (define (eval-builtin e op args env)
        (cond
          ((memq op '(vector-set! vector-fill!))
           ;; Any vector may be the one written, so the store is global.
           (raise! heap (max* (map (lambda (a) (eval-expr a env)) args)))
           whole)
          ((and (eq? op 'apply) (pair? args))
           (let ((spread (max* (map (lambda (a) (eval-expr a env)) (cdr args)))))
             (callback-level e (car args) env 'apply spread)))
          ((and (cfa-hof-callback-position op) (pair? args))
           (let* ((data (max* (map (lambda (a) (eval-expr a env)) (cdr args))))
                  (acc (accumulator-cell e))
                  (r (callback-level e (car args) env (cons 'hof op)
                                     (max data (cell-level heap) (cell-level acc)))))
             (when (memq op '(fold-left fold-right)) (raise! acc r))
             (case op
               ((map vector-map exists for-all) r)
               ((fold-left fold-right) (max r data))
               ((for-each vector-for-each string-for-each) whole)
               (else (max data (cell-level heap))))))
          (else
           (let ((r (builtin-level op (map (lambda (a) (eval-expr a env)) args))))
             ;; A tool or accessor may call back a lambda handed to it.
             (call-lambdas! e '() #f float)
             r))))

      ;; --- bodies ---
      (define (flatten-begins es)
        (apply append
               (map (lambda (e)
                      (if (and (pair? e) (eq? (car e) 'begin) (list? e))
                          (flatten-begins (cdr e))
                          (list e)))
                    es)))

      (define (define-name e)
        (and (pair? e) (eq? (car e) 'define) (pair? (cdr e))
             (if (pair? (cadr e)) (car (cadr e)) (cadr e))))

      (define (eval-body es env)
        (let* ((es (flatten-begins es))
               (env (fold-left (lambda (env e)
                                 (let ((n (define-name e)))
                                   (if (symbol? n) (bind env e n) env)))
                               env es)))
          (fold-left (lambda (last e) (eval-expr e env)) whole es)))

      ;; --- expressions ---
      (define (eval-expr e env)
        (cond
          ((symbol? e) (read-var env e))
          ((not (pair? e)) (datum-level e))
          ((not (list? e)) float)
          ((free-name? (car e) env)
           (if (memq (car e) special-forms)
               (eval-special e env)
               (eval-builtin e (car e) (cdr e) env)))
          (else
           (let* ((op (eval-expr (car e) env))
                  (levels (map (lambda (a) (eval-expr a env)) (cdr e))))
             (max op (call-lambdas! e levels #f float))))))

      (define (bind-value! form b env)
        (raise! (cell-of form (car b)) (eval-expr (cadr b) env)))

      ;; Each test is evaluated where the earlier ones are known to hold.
      (define (eval-chain tests env known)
        (let loop ((ts tests) (env env) (level whole))
          (if (null? ts)
              level
              (loop (cdr ts) (refine env (car ts) known)
                    (max level (eval-expr (car ts) env))))))

      (define (eval-cond clauses env)
        (let loop ((cs clauses) (env env) (level whole))
          (if (null? cs)
              level
              (let* ((c (car cs)) (test (car c)))
                (cond
                  ((eq? test 'else) (max level (eval-body (cdr c) env)))
                  ((null? (cdr c))
                   (loop (cdr cs) (refine env test #f) (max level (eval-expr test env))))
                  ((eq? (cadr c) '=>)
                   (let* ((t (eval-expr test env))
                          (f (eval-expr (caddr c) env)))
                     (loop (cdr cs) env (max level f (call-lambdas! c (list t) #f float)))))
                  (else
                   (eval-expr test env)
                   (loop (cdr cs) (refine env test #f)
                         (max level (eval-body (cdr c) (refine env test #t))))))))))

      (define (eval-quasi q env)
        (cond
          ((vector? q) (eval-quasi (vector->list q) env))
          ((not (pair? q)) (datum-level q))
          ((and (memq (car q) '(unquote unquote-splicing)) (pair? (cdr q)))
           (eval-expr (cadr q) env))
          (else (max (eval-quasi (car q) env) (eval-quasi (cdr q) env)))))

      (define (eval-special e env)
        (case (car e)
          ((quote) (datum-level (cadr e)))
          ((quasiquote) (eval-quasi (cadr e) env))
          ((define-record-type) whole)
          ((lambda) (eval-lambda e (cadr e) (cddr e) env))
          ((case-lambda)
           (for-each (lambda (c) (eval-lambda c (car c) (cdr c) env)) (cdr e))
           whole)
          ((define)
           (if (pair? (cadr e))
               (eval-lambda e (cdadr e) (cddr e) env)
               (when (pair? (cddr e))
                 (raise! (cell-of e (cadr e)) (eval-expr (caddr e) env))))
           whole)
          ((set!)
           (let ((level (eval-expr (caddr e) env)) (b (assq (cadr e) env)))
             (when b (raise! (cadr b) level)))
           whole)
          ((if)
           (let ((test (cadr e)))
             (eval-expr test env)
             (max (eval-expr (caddr e) (refine env test #t))
                  (if (pair? (cdddr e)) (eval-expr (cadddr e) (refine env test #f)) whole))))
          ((when unless)
           (eval-expr (cadr e) env)
           (eval-body (cddr e) (refine env (cadr e) (eq? (car e) 'when))))
          ((begin) (eval-body (cdr e) env))
          ((and) (eval-chain (cdr e) env #t))
          ((or) (eval-chain (cdr e) env #f))
          ((cond) (eval-cond (cdr e) env))
          ((case)
           (eval-expr (cadr e) env)
           (max* (map (lambda (c) (eval-body (cdr c) env)) (cddr e))))
          ((let)
           (if (symbol? (cadr e))
               (let* ((bs (caddr e))
                      (inits (map (lambda (b) (eval-expr (cadr b) env)) bs)))
                 (eval-lambda e (map car bs) (cdddr e) (bind env (cddr e) (cadr e)))
                 (call-lambdas! e inits #f float))
               (let ((bs (cadr e)))
                 (for-each (lambda (b) (bind-value! e b env)) bs)
                 (eval-body (cddr e) (bind-all env e (map car bs))))))
          ((let*)
           ;; Keyed on each binding, since let* may bind a name twice.
           (eval-body (cddr e)
             (fold-left (lambda (env b)
                          (bind-value! b b env)
                          (bind env b (car b)))
                        env (cadr e))))
          ((letrec letrec*)
           (let* ((bs (cadr e)) (env (bind-all env e (map car bs))))
             (for-each (lambda (b) (bind-value! e b env)) bs)
             (eval-body (cddr e) env)))
          ((let-values let*-values)
           (eval-body (cddr e)
             (fold-left
               (lambda (env2 b)
                 (let ((level (eval-expr (cadr b) (if (eq? (car e) 'let-values) env env2)))
                       (names (formal-names (car b))))
                   (for-each (lambda (n) (raise! (cell-of b n) level)) names)
                   (bind-all env2 b names)))
               env (cadr e))))
          ((do)
           (let* ((specs (cadr e)) (env2 (bind-all env e (map car specs))) (test (caddr e)))
             (hashtable-set! scopes e env2)
             (for-each (lambda (s)
                         (raise! (cell-of e (car s)) (eval-expr (cadr s) env)))
                       specs)
             (eval-expr (car test) env2)
             (let ((running (refine env2 (car test) #f)))
               (for-each (lambda (s)
                           (when (pair? (cddr s))
                             (raise! (cell-of e (car s)) (eval-expr (caddr s) running))))
                         specs)
               (eval-body (cdddr e) running))
             (eval-body (cdr test) (refine env2 (car test) #t))))
          ((parameterize)
           (for-each (lambda (b) (eval-expr (car b) env) (eval-expr (cadr b) env))
                     (cadr e))
           (call-lambdas! e '() #f float)
           (eval-body (cddr e) env))
          ((guard)
           (let* ((spec (cadr e)) (env2 (bind env spec (car spec))))
             (raise! (cell-of spec (car spec)) float)
             (max (eval-body (cddr e) env) (eval-cond (cdr spec) env2))))
          (else float)))

      ;; --- lambdas the program never calls ---

      ;; Labels reachable from label by one or more steps in graph.
      (define (reach graph label)
        (let ((seen (make-eqv-hashtable)))
          (let visit ((label label))
            (for-each (lambda (next)
                        (unless (hashtable-contains? seen next)
                          (hashtable-set! seen next #t)
                          (visit next)))
                      (hashtable-ref graph label '())))
          seen))

      ;; The lambdas no other part of the program calls. One in a recursive
      ;; group counts when nothing outside the group calls the group.
      (define (uncalled-lambdas)
        (let ((callees (make-eqv-hashtable)) (callers (make-eqv-hashtable)))
          (define (add! graph from to)
            (hashtable-update! graph from (lambda (ls) (cons to ls)) '()))
          (for-each (lambda (site)
                      (for-each (lambda (label)
                                  (add! callees (cfa-site-caller site) label)
                                  (add! callers label (cfa-site-caller site)))
                                (cfa-site-callee-labels site)))
                    (cfa-result-sites cfa))
          (filter (lambda (label)
                    (let ((down (reach callees label)))
                      (for-all (lambda (caller) (hashtable-contains? down caller))
                               (vector->list (hashtable-keys (reach callers label))))))
                  (map cfa-lambda-label (cfa-result-lambdas cfa)))))

      (for-each (lambda (l) (hashtable-set! sources (cfa-lambda-label l) l))
                (cfa-result-lambdas cfa))
      (for-each (lambda (label) (raise-formals! label '() float)) (uncalled-lambdas))
      (let loop ()
        (set! changed #f)
        (eval-body exprs '())
        (when changed (loop)))
      (make-exactness eval-expr scopes refine-all)))
)
