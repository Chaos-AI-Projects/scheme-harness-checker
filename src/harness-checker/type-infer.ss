;; type-infer.ss
;; Pass 2: Forward type inference and call-site checking.
;;
;; Single forward pass over the AST:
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
          ;; While a let body is probed for its set! values (HC-78), an alist
          ;; of (symbol . type), one entry per set!; #f otherwise
          (set-log #f))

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
                    (when set-log
                      (set! set-log (cons (cons (cadr expr) t) set-log)))))
                type:void)

               ;; Cond
               ((eq? head 'cond)
                (infer-cond expr env))

               ;; When/unless
               ((memq head '(when unless))
                (if (pair? (cdr expr))
                    (begin
                      (infer (cadr expr) env)
                      (let ((body (cddr expr)))
                        (if (pair? body)
                            (let loop ((remaining body))
                              (if (null? (cdr remaining))
                                  (infer (car remaining) env)
                                  (begin (infer (car remaining) env)
                                         (loop (cdr remaining)))))
                            type:void)))
                    type:void))

               ;; And/or. A later operand of an and runs only when the earlier
               ;; ones were true, so a bound symbol used as an operand is
               ;; narrowed for the rest of the chain (HC-77). A later operand
               ;; of an or runs only when the earlier ones were #f, so x in an
               ;; operand (not x) is narrowed the same way (HC-78).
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
                                    (cond
                                      ((eq? head 'and)
                                       (narrow-truthy (car remaining) env))
                                      ((negated-symbol (car remaining) env)
                                       => (lambda (sym) (narrow-truthy sym env)))
                                      (else env)))))))))

               ;; Case
               ((eq? head 'case)
                (when (pair? (cdr expr))
                  (infer (cadr expr) env))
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

      ;; After test is known true, a bound symbol test cannot be #f, so False
      ;; leaves its union. Bool stays: it may be #t. Any other test looks up
      ;; as Any and narrows nothing.
      (define (narrow-truthy test env)
        (let ((t (env-lookup test env)))
          (if (type-union? t)
              (cons (cons test
                          (simplify-union
                           (filter (lambda (m) (not (type=? m type:false)))
                                   (type-union-members t))))
                    env)
              env)))

      ;; x when test is (not x) and not is the builtin, else #f.
      (define (negated-symbol test env)
        (and (pair? test) (eq? (car test) 'not) (not (assq 'not env))
             (pair? (cdr test)) (symbol? (cadr test)) (null? (cddr test))
             (cadr test)))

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
               (new-env (append param-types-local env)))
          ;; Infer body in new env
          (let ((return-type
                 (scoped-log params (lambda () (infer-body body new-env)))))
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
               (let* ((name (caar rest))
                      (formals (cdar rest))
                      (params (extract-params formals))
                      (body (cdr rest))
                      ;; Look up Pass 1 constraints for this function
                      (fn-constraints (assq name param-types))
                      (param-env
                       (if fn-constraints
                           (cdr fn-constraints)
                           (map (lambda (p) (cons p type:any)) params)))
                      (new-env (append param-env env)))
                 (infer-body body new-env)))
              ;; (define name (lambda (params...) body...))
              ((and (symbol? (car rest)) (pair? (cdr rest))
                    (pair? (cadr rest)) (eq? (caadr rest) 'lambda))
               (let* ((name (car rest))
                      (lam (cadr rest))
                      (formals (cadr lam))
                      (params (extract-params formals))
                      (body (cddr lam))
                      (fn-constraints (assq name param-types))
                      (param-env
                       (if fn-constraints
                           (cdr fn-constraints)
                           (map (lambda (p) (cons p type:any)) params)))
                      (new-env (append param-env env)))
                 (infer-body body new-env)))
              ;; (define x val)
              ((and (symbol? (car rest)) (pair? (cdr rest)))
               (infer (cadr rest) env))
              (else (values))))))

      ;; ---------------------------------------------------------------
      ;; If
      ;; ---------------------------------------------------------------
      (define (infer-if expr env)
        (let ((parts (cdr expr)))
          (when (pair? parts)
            (infer (car parts) env))  ;; test
          (if (and (pair? parts) (pair? (cdr parts)))
              (let ((then-type (infer (cadr parts) env)))
                (if (pair? (cddr parts))
                    (let ((else-type (infer (caddr parts) env)))
                      (simplify-union (list then-type else-type)))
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
                 (let ((bindings (if (pair? (cdr rest)) (cadr rest) '()))
                       (body (if (pair? (cdr rest)) (cddr rest) '())))
                   (let* ((bind-env
                           (if (pair? bindings)
                               (map (lambda (b)
                                      (cons (car b)
                                            (if (pair? (cdr b))
                                                (infer (cadr b) env)
                                                type:any)))
                                    bindings)
                               '()))
                          (new-env (append bind-env env)))
                     (infer-let-body body new-env (map car bindings)))))

                ;; Regular let/letrec/let*
                (else
                 (let ((bindings (car rest))
                       (body (cdr rest)))
                   (if (not (pair? bindings))
                       (infer-body body env)
                       (let* ((bind-env
                               (cond
                                 ((eq? head 'let*)
                                  ;; Sequential binding
                                  (let loop ((remaining bindings) (acc-env env))
                                    (if (null? remaining)
                                        acc-env
                                        (let* ((b (car remaining))
                                               (var (car b))
                                               (val-type (if (pair? (cdr b))
                                                             (infer (cadr b) acc-env)
                                                             type:any)))
                                          (loop (cdr remaining)
                                                (cons (cons var val-type) acc-env))))))
                                 ((memq head '(letrec letrec*))
                                  ;; All names visible in init exprs
                                  (let ((pre-env
                                         (append
                                          (map (lambda (b) (cons (car b) type:any))
                                               bindings)
                                          env)))
                                    (append
                                     (map (lambda (b)
                                            (cons (car b)
                                                  (if (pair? (cdr b))
                                                      (infer (cadr b) pre-env)
                                                      type:any)))
                                          bindings)
                                     env)))
                                 (else
                                  ;; Regular let: init exprs in outer env
                                  (append
                                   (map (lambda (b)
                                          (cons (car b)
                                                (if (pair? (cdr b))
                                                    (infer (cadr b) env)
                                                    type:any)))
                                        bindings)
                                   env))))
                              (new-env bind-env))
                         (infer-let-body body new-env (map car bindings))))))))))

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
                    (infer-let-body (cdr rest)
                                    (append (map (lambda (v) (cons v type:any)) vars)
                                            env)
                                    vars)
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

      ;; A let-bound variable holds every value a set! in the body assigns
      ;; it, not only its init (HC-78). When the body has a set! of a bound
      ;; variable, a first pass logs each set! value's type and its errors
      ;; are dropped; the body is then checked with each such variable
      ;; widened to the union of its init and set! types. Any stays Any, and
      ;; a type still holding a signature's type variable, like cons's
      ;; (Pair a b), widens to Any: a union with it would reject a list.
      ;; A #f among them survives as (U False Any), so a use is accepted
      ;; only where a test has narrowed the #f away. The log is keyed by
      ;; name, so a let or lambda drops the entries for names it binds.
      (define (infer-let-body body env vars)
        (if (not (exists (lambda (v) (sets? v body)) vars))
            (infer-body body env)
            (let ((saved-errors errors)
                  (saved-log set-log))
              (set! set-log '())
              (infer-body body env)
              (let ((log set-log))
                (set! errors saved-errors)
                (set! set-log saved-log)
                (scoped-log vars
                  (lambda () (infer-body body (widen-set-vars vars log env))))))))

      ;; Runs thunk, then drops the set! entries it logged for vars.
      (define (scoped-log vars thunk)
        (let* ((before set-log)
               (result (thunk)))
          (when set-log
            (set! set-log
                  (let strip ((l set-log))
                    (cond
                      ((eq? l before) l)
                      ((memq (caar l) vars) (strip (cdr l)))
                      (else (cons (car l) (strip (cdr l))))))))
          result))

      (define (sets? var form)
        (and (pair? form)
             (not (eq? (car form) 'quote))
             (or (and (eq? (car form) 'set!) (pair? (cdr form))
                      (eq? (cadr form) var))
                 (sets? var (car form))
                 (sets? var (cdr form)))))

      (define (widen-set-vars vars log env)
        (fold-left
         (lambda (acc v)
           (let ((assigned (map cdr (filter (lambda (e) (eq? (car e) v)) log))))
             (if (null? assigned)
                 acc
                 (cons (cons v (widen (env-lookup v env) assigned)) acc))))
         env
         vars))

      (define (widen t assigned)
        (let ((members
               (apply append
                      (map (lambda (u)
                             (if (type-union? u) (type-union-members u) (list u)))
                           (cons t assigned)))))
          (cond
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
              (let loop ((remaining clauses) (types '()))
                (if (null? remaining)
                    (if (null? types)
                        type:void
                        (simplify-union types))
                    (let ((clause (car remaining)))
                      (if (pair? clause)
                          (begin
                            ;; Infer test (unless it's 'else')
                            (unless (eq? (car clause) 'else)
                              (infer (car clause) env))
                            ;; Infer body exprs
                            (let ((body-type (if (pair? (cdr clause))
                                                 (infer-body (cdr clause) env)
                                                 type:void)))
                              (loop (cdr remaining) (cons body-type types))))
                          (loop (cdr remaining) types))))))))

      ;; ---------------------------------------------------------------
      ;; Do: (do ((var init step) ...) (test result ...) command ...)
      ;; Inits see the outer env. Steps, test, results and commands see
      ;; the loop variables, bound to Any because a step may rebind them.
      ;; ---------------------------------------------------------------
      (define (infer-do expr env)
        (let* ((rest (cdr expr))
               (specs (if (and (pair? rest) (list? (car rest))) (car rest) '()))
               (specs (filter pair? specs))
               (loop-env
                (append (map (lambda (s) (cons (car s) type:any)) specs) env)))
          (for-each (lambda (s)
                      (when (pair? (cdr s))
                        (infer (cadr s) env)
                        (when (pair? (cddr s))
                          (infer (caddr s) loop-env))))
                    specs)
          (if (and (pair? rest) (pair? (cdr rest)))
              (let ((clause (cadr rest))
                    (commands (cddr rest)))
                (when (list? commands)
                  (for-each (lambda (c) (infer c loop-env)) commands))
                (if (pair? clause)
                    (begin
                      (infer (car clause) loop-env)
                      (if (and (pair? (cdr clause)) (list? (cdr clause)))
                          (infer-body (cdr clause) loop-env)
                          type:any))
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

      ;; Infer type of a body (sequence of expressions), returning last type
      (define (infer-body exprs env)
        (if (null? exprs)
            type:void
            (let loop ((remaining exprs))
              (if (null? (cdr remaining))
                  (infer (car remaining) env)
                  (begin
                    (infer (car remaining) env)
                    (loop (cdr remaining)))))))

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
        ;; Now infer each top-level expression
        (for-each (lambda (expr) (infer expr top-env)) exprs))

      ;; Return collected errors
      (reverse errors)))
)
