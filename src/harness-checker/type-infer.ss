;; type-infer.ss
;; Pass 2: Forward type inference and call-site checking.
;;
;; Forward pass over the AST, repeated until the set! types settle:
;; - Infers types of expressions from literals, known operators, and bindings
;; - Checks call sites against function signatures (arity + argument types)
;; - Uses Pass 1 results for user-defined function parameter types

(library (harness-checker type-infer)
  (export check-types
          type-error?
          type-error-kind
          type-error-expr
          type-error-expected
          type-error-actual
          type-error-function
          type-error-position)
  (import (rnrs)
          (only (harness-checker peg-walker) template-code)
          (harness-checker types))

  ;; ---------------------------------------------------------------
  ;; Type error records
  ;; ---------------------------------------------------------------
  (define-record-type type-error
    (fields kind       ;; 'arity | 'type-mismatch
            expr       ;; the offending expression
            expected   ;; expected type or arity range (string)
            actual     ;; actual type or arg count (string)
            function   ;; function name (symbol or #f)
            position)) ;; argument position (integer or #f)

  ;; ---------------------------------------------------------------
  ;; Main entry point
  ;; ---------------------------------------------------------------

  ;; Check types in a list of expressions.
  ;; signatures: alist of (symbol . type) from type-signatures.scm
  ;; param-types: alist of (fn-name . ((param . type) ...)) from Pass 1
  ;; param-arities: alist of (fn-name fixed-count has-rest?) from Pass 1
  ;; Returns: list of type-error records
  (define (check-types exprs signatures param-types param-arities)
    (let ((errors '())
          ;; A variable is one cell, a (symbol . type) pair in the environment,
          ;; so an inner variable of the same name is never confused with it.
          ;; sites maps a let variable's cell to its (name init) binding form.
          (sites (make-eq-hashtable))
          ;; Cells that hold what a test showed of an outer cell of that name
          (narrowed (make-eq-hashtable))
          ;; set! form -> the binding form of the variable it assigns
          (targets (make-eq-hashtable))
          ;; Binding form -> types of the values its set! forms give it, and
          ;; set! form -> types of the values it gives
          (assigned (make-eq-hashtable))
          (assigned-grew? #f))

      (define (record-error! err)
        (set! errors (cons err errors)))

      ;; Type environment: alist of (symbol . type)
      ;; Lookup with fallback to Any
      (define (env-lookup sym env)
        (let ((entry (assq sym env)))
          (if entry (cdr entry) type:any)))

      ;; ---------------------------------------------------------------
      ;; Type inference for expressions
      ;; ---------------------------------------------------------------

      ;; Infer the type of an expression in the given environment.
      ;; Also performs call-site checking as a side effect.
      (define (infer expr env)
        (cond
          ;; Literals
          ((number? expr) type:number)
          ((string? expr) type:string)
          ((boolean? expr) (if expr type:bool type:false))
          ((char? expr) type:char)
          ((null? expr) type:null)

          ;; Symbols: look up in environment, then signatures.
          ;; A bound name shadows a builtin even when its type is Any.
          ((symbol? expr)
           (if (assq expr env)
               (env-lookup expr env)
               (let ((sig (assq expr signatures)))
                 (if sig (cdr sig) type:any))))

          ;; Pairs (applications and special forms)
          ((pair? expr)
           (let ((head (car expr)))
             (cond
               ;; Quote
               ((eq? head 'quote)
                (if (pair? (cdr expr))
                    (infer-quoted (cadr expr))
                    type:any))

               ;; Quasiquote: data but for the unquoted code (HC-134)
               ((eq? head 'quasiquote)
                (for-each (lambda (e) (infer e env)) (template-code (cdr expr)))
                type:any)

               ;; Lambda
               ((eq? head 'lambda)
                (infer-lambda expr env))

               ;; Each case-lambda clause binds its formals like a lambda,
               ;; a dotted list included (HC-86)
               ((eq? head 'case-lambda)
                (when (list? (cdr expr))
                  (for-each (lambda (clause)
                              (when (and (pair? clause) (list? (cdr clause)))
                                (infer-lambda (cons 'lambda clause) env)))
                            (cdr expr)))
                type:any)

               ;; Define
               ((eq? head 'define)
                (infer-define expr env)
                type:void)

               ;; If
               ((eq? head 'if)
                (infer-if expr env))

               ;; Let forms
               ((memq head '(let let* letrec letrec*))
                (infer-let expr env))

               ((memq head '(let-values let*-values))
                (infer-let-values expr env))

               ;; Begin
               ((eq? head 'begin)
                (infer-begin expr env))

               ;; Set!
               ((eq? head 'set!)
                (when (and (pair? (cdr expr)) (pair? (cddr expr)))
                  (let ((t (infer (caddr expr) env)))
                    (record-set! expr (assq (cadr expr) env) t)))
                type:void)

               ;; Cond
               ((eq? head 'cond)
                (infer-cond expr env))

               ;; When/unless
               ((memq head '(when unless))
                (if (pair? (cdr expr))
                    (let ((test (cadr expr)))
                      (infer test env)
                      (infer-body (cddr expr)
                                  (after test (eq? head 'when) env)))
                    type:void))

               ;; And/or. A later operand of an and runs only when the earlier
               ;; ones were true, and one of an or when they were #f, so each
               ;; operand sees what the ones before it showed (HC-77, HC-78).
               ((memq head '(and or))
                (let ((sub-exprs (cdr expr)))
                  (if (null? sub-exprs)
                      type:bool
                      (let loop ((remaining sub-exprs) (env env))
                        (let ((t (infer (car remaining) env)))
                          (if (null? (cdr remaining))
                              (if (and (eq? head 'and) (pair? (cdr sub-exprs)))
                                  (or-false t)
                                  t)
                              (loop (cdr remaining)
                                    (after (car remaining) (eq? head 'and) env))))))))

               ;; Case: any clause may run
               ((eq? head 'case)
                (when (and (pair? (cdr expr)) (list? (cddr expr)))
                  (let ((key (cadr expr)))
                    (infer key env)
                    (let ((env (reassign key env)))
                      (for-each (lambda (clause)
                                  (when (and (pair? clause) (list? (cdr clause)))
                                    (infer-body (cdr clause) env)))
                                (cddr expr)))))
                type:any)

               ;; Do
               ((eq? head 'do)
                (infer-do expr env))

               ;; Function application
               ((symbol? head)
                (infer-application head (cdr expr) expr env))

               ;; Application with expression in head position
               (else
                (infer head env)
                (for-each (lambda (arg) (infer arg env)) (cdr expr))
                type:any))))

          ;; Vectors, other literals
          (else type:any)))

      ;; An and of two or more operands returns #f when an earlier one fails,
      ;; whatever its last operand's type. Any stays Any.
      (define (or-false t)
        (if (or (type-any? t) (type-var? t))
            t
            (simplify-union
             (append (if (type-union? t) (type-union-members t) (list t))
                     (list type:false)))))

      ;; ---------------------------------------------------------------
      ;; Narrowing: what a test shows about the variables in it
      ;; ---------------------------------------------------------------

      ;; The environment once test has run and was true (truth #t) or #f
      (define (after test truth env)
        (cond
          ((symbol? test) (narrow test 'true truth env))
          ((and (pair? test) (pair? (cdr test)) (list? (cdr test))
                (not (assq (car test) env)))
           (let ((arg (cadr test)))
             (cond
               ((eq? (car test) (if truth 'and 'or))
                (fold-left (lambda (acc arg) (after arg truth acc)) env (cdr test)))
               ((not (null? (cddr test))) (reassign test env))
               ((eq? (car test) 'not) (after arg (not truth) env))
               ((and (symbol? arg) (assq (car test) type-predicates))
                => (lambda (p) (narrow arg (cdr p) truth env)))
               (else (reassign test env)))))
          (else (reassign test env))))

      ;; Predicate -> the base type it holds for. pair? holds for no base type.
      (define type-predicates
        '((null? . Null) (number? . Number) (string? . String)
          (char? . Char) (symbol? . Symbol) (pair? . pair)))

      ;; Drops from sym's type the members that cannot pass the test, or that
      ;; cannot fail it when truth is #f. With no member left the code under
      ;; the test cannot run, and the empty union fits every argument.
      (define (narrow sym kind truth env)
        (let ((cell (assq sym env)))
          (if (not cell)
              env
              (let* ((members (type-members (cdr cell)))
                     (kept (filter
                            (lambda (m)
                              (not (eq? (passes-test m kind) (if truth 'no 'yes))))
                            members)))
                (if (= (length kept) (length members))
                    env
                    (cons (narrowed-cell cell (join kept)) env))))))

      ;; A cell of type t for the same variable as cell
      (define (narrowed-cell cell t)
        (let ((new (cons (car cell) t)))
          (hashtable-set! narrowed new #t)
          (hashtable-set! sites new (hashtable-ref sites cell #f))
          new))

      ;; Whether every value of type m passes the test kind: yes, no or maybe
      (define (passes-test m kind)
        (cond
          ((or (type-any? m) (type-var? m)) 'maybe)
          ((eq? kind 'true)
           (cond ((type=? m type:false) 'no)
                 ((type=? m type:bool) 'maybe)
                 (else 'yes)))
          ((type-base? m) (if (eq? (type-base-name m) kind) 'yes 'no))
          ((type-record? m) 'maybe)
          ((type-list? m) (if (memq kind '(pair Null)) 'maybe 'no))
          ((type-pair? m) (if (eq? kind 'pair) 'yes 'no))
          (else 'no)))

      ;; The environment once form has run: a narrowed variable may also hold
      ;; what a set! in form gave it. The body of a loop or a procedure starts
      ;; from this too, as it may run again. A set! is not seen by a procedure
      ;; made before it, by another part of the same call, or by the caller
      ;; of a procedure that holds it: the checker prefers a missed error to
      ;; a false one.
      (define (reassign form env)
        (if (not (exists (lambda (cell) (hashtable-ref narrowed cell #f)) env))
            env
            (let ((sets (known-sets form)))
              (map (lambda (cell)
                     (let ((types (if (hashtable-ref narrowed cell #f)
                                      (types-given sets (hashtable-ref sites cell #f))
                                      '())))
                       (if (null? types)
                           cell
                           (narrowed-cell cell (widen (cdr cell) types)))))
                   env))))

      (define (types-given sets site)
        (apply append
               (map (lambda (s) (hashtable-ref assigned s '()))
                    (filter (lambda (s) (eq? (hashtable-ref targets s #f) site))
                            sets))))

      ;; The set! forms in form that assign a let variable
      (define (known-sets form)
        (let walk ((form form) (found '()))
          (if (pair? form)
              (walk (car form)
                    (walk (cdr form)
                          (if (hashtable-ref targets form #f) (cons form found) found)))
              found)))

      ;; The members of a type, those of nested unions included
      (define (type-members t)
        (if (type-union? t)
            (apply append (map type-members (type-union-members t)))
            (list t)))

      ;; The union of types; none, or only empty unions, give the empty union
      (define (join types)
        (let ((live (filter (lambda (t) (pair? (type-members t))) types)))
          (if (null? live)
              (make-type-union '())
              (simplify-union live))))

      ;; ---------------------------------------------------------------
      ;; Infer type of quoted data
      ;; ---------------------------------------------------------------
      (define (infer-quoted datum)
        (cond
          ((number? datum) type:number)
          ((string? datum) type:string)
          ((boolean? datum) type:bool)
          ((char? datum) type:char)
          ((symbol? datum) type:symbol)
          ((null? datum) type:null)
          ((pair? datum)
           ;; Try to determine if it's a proper list
           (if (list? datum)
               (make-type-list (infer-quoted-list-elem datum))
               (make-type-pair (infer-quoted (car datum))
                               (infer-quoted (cdr datum)))))
          (else type:any)))

      (define (infer-quoted-list-elem datum)
        (if (null? datum)
            type:any
            (let ((first-type (infer-quoted (car datum))))
              ;; Check if all elements have same type
              (if (for-all (lambda (e) (type=? (infer-quoted e) first-type))
                           (cdr datum))
                  first-type
                  type:any))))

      ;; ---------------------------------------------------------------
      ;; Lambda inference
      ;; ---------------------------------------------------------------
      (define (infer-lambda expr env)
        (let* ((formals (cadr expr))
               (body (cddr expr))
               (params (extract-params formals))
               (param-types-local
                (map (lambda (p) (cons p type:any)) params))
               (new-env (append param-types-local (reassign body env))))
          ;; Infer body in new env
          (let ((return-type (infer-body body new-env)))
            ;; A rest formal makes the lambda variadic over its fixed formals (HC-93)
            (if (list? formals)
                (make-type-fn (map (lambda (_) type:any) params) return-type)
                (make-type-fn-variadic type:any return-type
                                       (fixed-formal-count formals))))))

      ;; ---------------------------------------------------------------
      ;; Define
      ;; ---------------------------------------------------------------
      (define (infer-define expr env)
        (let ((rest (cdr expr)))
          (when (pair? rest)
            (cond
              ;; (define (f args...) body...)
              ((pair? (car rest))
               (infer-define-body (caar rest) (cdar rest) (cdr rest) env))
              ;; (define name (lambda (params...) body...))
              ((and (symbol? (car rest)) (pair? (cdr rest))
                    (pair? (cadr rest)) (eq? (caadr rest) 'lambda))
               (let ((lam (cadr rest)))
                 (infer-define-body (car rest) (cadr lam) (cddr lam) env)))
              ;; (define x val)
              ((and (symbol? (car rest)) (pair? (cdr rest)))
               (infer (cadr rest) env))
              (else (values))))))

      ;; Each parameter gets its type from Pass 1, which knows top-level
      ;; functions only: an inner define may share a name with one.
      (define (infer-define-body name formals body env)
        (let* ((found (assq name param-types))
               (constraints (if found (cdr found) '()))
               (param-env (map (lambda (p)
                                 (let ((c (assq p constraints)))
                                   (cons p (if c (cdr c) type:any))))
                               (extract-params formals))))
          (infer-body body (append param-env (reassign body env)))))

      ;; ---------------------------------------------------------------
      ;; If
      ;; ---------------------------------------------------------------
      (define (infer-if expr env)
        (let ((parts (cdr expr)))
          (when (pair? parts)
            (infer (car parts) env))  ;; test
          (if (and (pair? parts) (pair? (cdr parts)))
              (let ((then-type (infer (cadr parts) (after (car parts) #t env))))
                (if (pair? (cddr parts))
                    (join (list then-type
                                (infer (caddr parts) (after (car parts) #f env))))
                    then-type))
              type:any)))

      ;; ---------------------------------------------------------------
      ;; Let forms
      ;; ---------------------------------------------------------------
      (define (infer-let expr env)
        (let* ((head (car expr))
               (rest (cdr expr)))
          (if (not (pair? rest))
              type:any
              (cond
                ;; Named let: (let name ((var val) ...) body...)
                ((and (eq? head 'let) (symbol? (car rest)))
                 (let ((bindings (if (and (pair? (cdr rest)) (pair? (cadr rest)))
                                     (cadr rest)
                                     '()))
                       (body (if (pair? (cdr rest)) (cddr rest) '())))
                   (infer-body body
                               (append (map (lambda (b) (bind b env)) bindings)
                                       (cons (cons (car rest) type:any)
                                             (reassign (cdr rest) env))))))

                ;; Regular let/letrec/let*
                (else
                 (let ((bindings (if (pair? (car rest)) (car rest) '()))
                       (body (cdr rest)))
                   (infer-body
                    body
                    (cond
                      ((eq? head 'let*)
                       ;; Sequential binding
                       (fold-left (lambda (acc b)
                                    (cons (bind b acc) (reassign b acc)))
                                  env bindings))
                      ((memq head '(letrec letrec*))
                       ;; All names visible in init exprs
                       (let* ((outer (reassign bindings env))
                              (pre-env (append (map (lambda (b) (cell-for b type:any))
                                                    bindings)
                                               outer)))
                         (append (map (lambda (b) (bind b pre-env)) bindings)
                                 outer)))
                      (else
                       ;; Regular let: init exprs in outer env
                       (append (map (lambda (b) (bind b env)) bindings)
                               (reassign bindings env)))))))))))

      ;; The cell for binding form b, whose init sees env. The variable holds
      ;; every value a set! gives it, not only its init (HC-78).
      (define (bind b env)
        (cell-for b (widen (if (pair? (cdr b)) (infer (cadr b) env) type:any)
                           (hashtable-ref assigned b '()))))

      (define (cell-for b t)
        (let ((cell (cons (car b) t)))
          (hashtable-set! sites cell b)
          cell))

      ;; (let-values ((formals init) ...) body ...). Formals take any lambda
      ;; shape, a dotted list or a bare symbol included, and bind Any: the
      ;; checker does not type multiple values (HC-86). let-values inits
      ;; see the outer env; let*-values inits see the earlier formals.
      (define (infer-let-values expr env)
        (let ((rest (cdr expr)))
          (if (not (and (pair? rest) (list? (car rest)) (list? (cdr rest))))
              type:any
              (let loop ((bindings (filter pair? (car rest)))
                         (init-env env)
                         (vars '()))
                (if (null? bindings)
                    (infer-body (cdr rest)
                                (append (map (lambda (v) (cons v type:any)) vars)
                                        (reassign (car rest) env)))
                    (let* ((b (car bindings))
                           (bound (filter symbol? (extract-params (car b)))))
                      (when (pair? (cdr b))
                        (infer (cadr b) init-env))
                      (loop (cdr bindings)
                            (if (eq? (car expr) 'let*-values)
                                (append (map (lambda (v) (cons v type:any)) bound)
                                        init-env)
                                init-env)
                            (append bound vars))))))))

      ;; Notes a value that the set! form expr gives the variable of cell. Only
      ;; a let variable has a site; the others are typed Any or by Pass 1.
      (define (record-set! expr cell t)
        (let ((site (and cell (hashtable-ref sites cell #f))))
          (when site
            (hashtable-set! targets expr site)
            (add-types! site t)
            (add-types! expr t))))

      (define (add-types! key t)
        (for-each
         (lambda (m)
           (let ((m (forget-return m))
                 (known (hashtable-ref assigned key '())))
             (unless (exists (lambda (u) (type=? u m)) known)
               (hashtable-set! assigned key (cons m known))
               (set! assigned-grew? #t))))
         (type-members t)))

      ;; A procedure's return type is the only one that can hold a variable's
      ;; own type, as in (set! k (lambda () k)). It counts as Any here, or k's
      ;; type would grow in every pass and the passes would never end.
      (define (forget-return t)
        (cond
          ((type-fn? t) (make-type-fn (type-fn-params t) type:any))
          ((type-fn-variadic? t)
           (make-type-fn-variadic (type-fn-variadic-param t) type:any
                                  (type-fn-variadic-min-arity t)))
          (else t)))

      ;; The union of an init's type and the types assigned. Any stays Any,
      ;; and a type still holding a signature's type variable, like cons's
      ;; (Pair a b), widens to Any: a union with it would reject a list.
      ;; A #f among them survives as (U False Any), so a use is accepted
      ;; only where a test has narrowed the #f away.
      (define (widen t assigned)
        (let ((members (append (type-members t) assigned)))
          (cond
            ((null? assigned) t)
            ((not (exists (lambda (u) (or (type-any? u) (mentions-type-var? u)))
                          members))
             (simplify-union members))
            ((exists (lambda (u) (type=? u type:false)) members)
             (make-type-union (list type:false type:any)))
            (else type:any))))

      ;; Types are tagged vectors whose fields hold types, lists of types
      ;; and record field alists, so a walk over all three finds a var.
      (define (mentions-type-var? t)
        (cond
          ((type-var? t) #t)
          ((vector? t) (mentions-type-var? (vector->list t)))
          ((pair? t) (or (mentions-type-var? (car t))
                         (mentions-type-var? (cdr t))))
          (else #f)))

      ;; ---------------------------------------------------------------
      ;; Begin
      ;; ---------------------------------------------------------------
      (define (infer-begin expr env)
        (infer-body (cdr expr) env))

      ;; ---------------------------------------------------------------
      ;; Cond
      ;; ---------------------------------------------------------------
      (define (infer-cond expr env)
        (let ((clauses (cdr expr)))
          (if (null? clauses)
              type:void
              ;; A clause runs only when the tests before it were #f
              (let loop ((remaining clauses) (types '()) (env env))
                (if (null? remaining)
                    (if (null? types)
                        type:void
                        (join types))
                    (let ((clause (car remaining)))
                      (if (pair? clause)
                          (begin
                            ;; Infer test (unless it's 'else')
                            (unless (eq? (car clause) 'else)
                              (infer (car clause) env))
                            ;; Infer body exprs
                            (let ((body-type (if (pair? (cdr clause))
                                                 (infer-body (cdr clause)
                                                             (after (car clause) #t env))
                                                 type:void)))
                              (loop (cdr remaining)
                                    (cons body-type types)
                                    (after (car clause) #f env))))
                          (loop (cdr remaining) types env))))))))

      ;; ---------------------------------------------------------------
      ;; Do: (do ((var init step) ...) (test result ...) command ...)
      ;; Inits see the outer env. Steps, test, results and commands see
      ;; the loop variables, bound to Any because a step may rebind them.
      ;; Commands and steps run when the test was #f, results when it was true.
      ;; ---------------------------------------------------------------
      (define (infer-do expr env)
        (let* ((rest (cdr expr))
               (specs (if (and (pair? rest) (list? (car rest))) (car rest) '()))
               (specs (filter pair? specs))
               (loop-env
                (append (map (lambda (s) (cons (car s) type:any)) specs)
                        (reassign rest env)))
               (clause (if (and (pair? rest) (pair? (cdr rest))) (cadr rest) '()))
               (commands (if (pair? clause) (cddr rest) '()))
               (go-env (if (pair? clause) (after (car clause) #f loop-env) loop-env))
               (step-env (reassign commands go-env)))
          (for-each (lambda (s)
                      (when (pair? (cdr s))
                        (infer (cadr s) env)
                        (when (pair? (cddr s))
                          (infer (caddr s) step-env))))
                    specs)
          (when (list? commands)
            (infer-body commands go-env))
          (if (pair? clause)
              (begin
                (infer (car clause) loop-env)
                (if (and (pair? (cdr clause)) (list? (cdr clause)))
                    (infer-body (cdr clause) (after (car clause) #t loop-env))
                    type:any))
              type:any)))

      ;; ---------------------------------------------------------------
      ;; Function application checking
      ;; ---------------------------------------------------------------
      (define (infer-application fn args call-expr env)
        (let ((arg-types (map (lambda (a) (infer a env)) args))
              (argc (length args)))

          ;; Look up function signature
          (let ((sig-entry (assq fn signatures)))
            (if sig-entry
                (let ((fn-type (cdr sig-entry)))
                  (cond
                    ;; Fixed-arity function
                    ((type-fn? fn-type)
                     (let ((expected-params (type-fn-params fn-type))
                           (return-type (type-fn-return fn-type)))
                       ;; Check arity
                       (let ((expected-arity (length expected-params)))
                         (unless (= argc expected-arity)
                           (record-error!
                            (make-type-error
                             'arity
                             call-expr
                             (number->string expected-arity)
                             (number->string argc)
                             fn
                             #f))))
                       ;; Check argument types
                       (let loop ((params expected-params)
                                  (actuals arg-types)
                                  (pos 0))
                         (when (and (pair? params) (pair? actuals))
                           (let ((expected (car params))
                                 (actual (car actuals)))
                             (unless (or (type-any? expected)
                                         (type-any? actual)
                                         (type-var? expected)
                                         (type-var? actual)
                                         (subtype? actual expected))
                               (record-error!
                                (make-type-error
                                 'type-mismatch
                                 call-expr
                                 (type->string expected)
                                 (type->string actual)
                                 fn
                                 (+ pos 1)))))
                           (loop (cdr params) (cdr actuals) (+ pos 1))))
                       ;; Return type
                       (if (type-var? return-type)
                           type:any
                           return-type)))

                    ;; Variadic function
                    ((type-fn-variadic? fn-type)
                     (let ((param-type (type-fn-variadic-param fn-type))
                           (return-type (type-fn-variadic-return fn-type))
                           (min-arity (type-fn-variadic-min-arity fn-type)))
                       ;; Check minimum arity
                       (when (< argc min-arity)
                         (record-error!
                          (make-type-error
                           'arity
                           call-expr
                           (string-append (number->string min-arity) "+")
                           (number->string argc)
                           fn
                           #f)))
                       ;; Check each argument type
                       (unless (or (type-any? param-type) (type-var? param-type))
                         (let loop ((actuals arg-types) (pos 0))
                           (when (pair? actuals)
                             (let ((actual (car actuals)))
                               (unless (or (type-any? actual)
                                           (type-var? actual)
                                           (subtype? actual param-type))
                                 (record-error!
                                  (make-type-error
                                   'type-mismatch
                                   call-expr
                                   (type->string param-type)
                                   (type->string actual)
                                   fn
                                   (+ pos 1)))))
                             (loop (cdr actuals) (+ pos 1)))))
                       ;; Return type
                       (if (type-var? return-type)
                           type:any
                           return-type)))

                    (else type:any)))

                ;; Not in signatures — check if it's a user-defined function
                ;; with Pass 1 constraints
                (let ((user-fn (assq fn param-types))
                      (user-arity (assq fn param-arities)))
                  ;; Check arity for user-defined functions
                  (when user-arity
                    (let ((fixed-count (cadr user-arity))
                          (has-rest? (caddr user-arity)))
                      (if has-rest?
                          ;; Variadic: check minimum arity
                          (when (< argc fixed-count)
                            (record-error!
                             (make-type-error
                              'arity
                              call-expr
                              (string-append (number->string fixed-count) "+")
                              (number->string argc)
                              fn
                              #f)))
                          ;; Fixed arity: check exact match
                          (unless (= argc fixed-count)
                            (record-error!
                             (make-type-error
                              'arity
                              call-expr
                              (number->string fixed-count)
                              (number->string argc)
                              fn
                              #f))))))
                  (if user-fn
                      (let ((param-constraints (cdr user-fn)))
                        ;; Check argument types against inferred constraints
                        (let loop ((constraints param-constraints)
                                   (actuals arg-types)
                                   (pos 0))
                          (when (and (pair? constraints) (pair? actuals))
                            (let ((expected (cdar constraints))
                                  (actual (car actuals)))
                              (unless (or (type-any? expected)
                                          (type-any? actual)
                                          (type-var? expected)
                                          (type-var? actual)
                                          (subtype? actual expected))
                                (record-error!
                                 (make-type-error
                                  'type-mismatch
                                  call-expr
                                  (type->string expected)
                                  (type->string actual)
                                  fn
                                  (+ pos 1)))))
                            (loop (cdr constraints) (cdr actuals) (+ pos 1))))
                        type:any)
                      ;; Completely unknown function
                      type:any))))))

      ;; ---------------------------------------------------------------
      ;; Helpers
      ;; ---------------------------------------------------------------

      ;; Infer type of a body (sequence of expressions), returning last type.
      ;; A name the body defines hides an outer one throughout, and each
      ;; expression sees the narrowing that the ones before it left.
      (define (infer-body exprs env)
        (let ((defines (body-defines exprs)))
          (let loop ((remaining exprs)
                     (env (append (map (lambda (name) (cons name type:any))
                                       (map define-name defines))
                                  (reassign defines env))))
            (cond
              ((null? remaining) type:void)
              ((null? (cdr remaining)) (infer (car remaining) env))
              (else
               (infer (car remaining) env)
               (loop (cdr remaining) (reassign (car remaining) env)))))))

      ;; The define forms of a body, those spliced in by a begin included
      (define (body-defines exprs)
        (apply append
               (map (lambda (e)
                      (cond
                        ((not (and (pair? e) (list? e))) '())
                        ((eq? (car e) 'begin) (body-defines (cdr e)))
                        ((and (eq? (car e) 'define) (pair? (cdr e))) (list e))
                        (else '())))
                    exprs)))

      (define (define-name d)
        (if (pair? (cadr d)) (caadr d) (cadr d)))

      ;; Number of formals before a rest formal
      (define (fixed-formal-count formals)
        (if (pair? formals)
            (+ 1 (fixed-formal-count (cdr formals)))
            0))

      ;; Extract parameter symbols from formals
      (define (extract-params formals)
        (cond
          ((null? formals) '())
          ((symbol? formals) (list formals))
          ((pair? formals)
           (cons (car formals) (extract-params (cdr formals))))
          (else '())))

      ;; ---------------------------------------------------------------
      ;; Run the checker
      ;; ---------------------------------------------------------------

      ;; Build initial type environment from top-level defines
      (define (build-top-env exprs)
        (let loop ((remaining exprs) (env '()))
          (if (null? remaining)
              env
              (let ((expr (car remaining)))
                (if (and (pair? expr) (eq? (car expr) 'define))
                    (let ((rest (cdr expr)))
                      (cond
                        ;; (define (f args...) body...)
                        ((and (pair? rest) (pair? (car rest)))
                         (let ((name (caar rest)))
                           (loop (cdr remaining)
                                 (cons (cons name type:any) env))))
                        ;; (define x val)
                        ((and (pair? rest) (symbol? (car rest)))
                         (let ((name (car rest)))
                           (loop (cdr remaining)
                                 (cons (cons name type:any) env))))
                        (else (loop (cdr remaining) env))))
                    (loop (cdr remaining) env))))))

      (let ((top-env (build-top-env exprs)))
        ;; Now infer each top-level expression, again while a set! has added
        ;; a type that an earlier use of its variable may not have seen. The last
        ;; pass saw them all, so only its errors count.
        (let loop ()
          (set! errors '())
          (set! assigned-grew? #f)
          (for-each (lambda (expr) (infer expr top-env)) exprs)
          (when assigned-grew? (loop))))

      ;; Return collected errors
      (reverse errors)))
)
