;; peg-walker.ss
;; PEG-based s-expression tree walker for whitelist checking.
;;
;; Uses packrat PEG patterns to match Scheme form structures,
;; with a fused single-pass design that carries the lexical
;; environment as an inherited attribute.
;;
;; Architecture (from issue #248):
;;   Pass 0: Forbidden form detection (PEG match on heads)
;;   Pass 1+2 fused: Walk tree with PEG rules, threading env,
;;                    collecting unbound references
;;   Pass 3+4: Set operations (pure Scheme, no PEG)

(library (harness-checker peg-walker)
  (export peg-collect peg-collect-unbound chez-syntax? template-code)
  (import (rnrs)
          (only (chezscheme) top-level-syntax? top-level-bound?
                scheme-environment box? unbox)
          (packrat-ext packrat))

  ;; ---------------------------------------------------------------
  ;; Token encoding for s-expression elements
  ;; ---------------------------------------------------------------
  ;; Each element of an s-expression list becomes a packrat token
  ;; (kind . value):
  ;;   symbol  → (the-symbol . the-symbol)   — kind IS the symbol
  ;;   pair    → (#\L . the-pair)            — #\L marks a list/pair
  ;;   other   → (#\A . the-value)           — #\A marks an atom
  ;;
  ;; Why symbols use themselves as the kind: this lets PEG rules
  ;; match keywords directly (e.g. 'define, 'lambda) without an
  ;; extra symbol-kind tag or lookup table.

  (define (sexpr-token elem)
    (cond
      ((symbol? elem) (cons elem elem))
      ((pair? elem)   (cons #\L elem))
      (else           (cons #\A elem))))

  ;; Convert a list of s-expression elements to a packrat token generator
  (define (list->generator elems)
    (let ((remaining elems))
      (lambda ()
        (if (null? remaining)
            (values #f #f)
            (let ((elem (car remaining)))
              (set! remaining (cdr remaining))
              (values #f (sexpr-token elem)))))))

  ;; Parse a list's elements with the given packrat parser
  (define (parse-list-elements parser elems)
    (let ((results (base-generator->results (list->generator elems))))
      (parser results)))

  ;; ---------------------------------------------------------------
  ;; Token-kind predicates for PEG rules
  ;; ---------------------------------------------------------------
  (define (list-kind? k) (eqv? k #\L))
  (define (any-kind? k) (or (symbol? k) (eqv? k #\L) (eqv? k #\A)))

  ;; ---------------------------------------------------------------
  ;; PEG grammar for form recognition
  ;; ---------------------------------------------------------------
  ;; The grammar matches the head of a form and extracts components.
  ;; Returns a tagged list describing the form type and its parts.
  ;;
  ;; Semantic values:
  ;;   (define-fn <signature> <body-exprs>)
  ;;   (define-var <name> <val>)
  ;;   (lambda-form <formals> <body-exprs>)
  ;;   (let-form <bindings> <body-exprs>)
  ;;   (named-let <name> <bindings> <body-exprs>)
  ;;   (letrec-form <bindings> <body-exprs>)
  ;;   (let*-form <bindings> <body-exprs>)
  ;;   (case-lambda-form <clauses>)
  ;;   (do-form <bindings> <termination> <body-exprs>)
  ;;   (let-values-form <bindings> <body-exprs>)
  ;;   (case-form <key> <clauses>)
  ;;   (guard-form <guard-clause> <body-exprs>)
  ;;   (parameterize-form <bindings> <body-exprs>)
  ;;   (set!-form <var-or-expr> <val>)
  ;;   (quote-form)
  ;;   (begin-form <body-exprs>)
  ;;   (if-form <exprs>)
  ;;   (cond-form <clauses>)
  ;;   (when-form <exprs>)
  ;;   (unless-form <exprs>)
  ;;   (and-form <exprs>)
  ;;   (or-form <exprs>)
  ;;   (forbidden <head> <rest>)
  ;;   (generic <all-elems>)

  (define form-parser
    (packrat-parser
     form

     (form
      ;; (define (name . params) body ...)
      (('define sig <- (? list-kind?) body <- rest-elems)
       (list 'define-fn sig body))
      ;; (define name expr)
      (('define name <- (? symbol?) val <- (? any-kind?))
       (list 'define-var name val))
      ;; (define name) — no value
      (('define name <- (? symbol?))
       (list 'define-var name #f))

      ;; (lambda formals body ...)
      (('lambda formals <- (? any-kind?) body <- rest-elems)
       (list 'lambda-form formals body))

      ;; (let name ((var val) ...) body ...) — named let
      (('let name <- (? symbol?) bindings <- (? any-kind?) body <- rest-elems)
       (list 'named-let name bindings body))
      ;; (let ((var val) ...) body ...)
      (('let bindings <- (? any-kind?) body <- rest-elems)
       (list 'let-form bindings body))

      ;; (letrec ((var val) ...) body ...)
      (('letrec bindings <- (? any-kind?) body <- rest-elems)
       (list 'letrec-form bindings body))

      ;; (letrec* ((var val) ...) body ...)
      (('letrec* bindings <- (? any-kind?) body <- rest-elems)
       (list 'letrec-form bindings body))

      ;; (let* ((var val) ...) body ...)
      (('let* bindings <- (? any-kind?) body <- rest-elems)
       (list 'let*-form bindings body))

      ;; (case-lambda clauses ...)
      (('case-lambda clauses <- rest-elems)
       (list 'case-lambda-form clauses))

      ;; (do ((var init step) ...) (test expr ...) body ...)
      (('do bindings <- (? any-kind?) termination <- (? any-kind?) body <- rest-elems)
       (list 'do-form bindings termination body))

      ;; (let-values (((vars ...) expr) ...) body ...)
      (('let-values bindings <- (? any-kind?) body <- rest-elems)
       (list 'let-values-form bindings body))

      ;; (case expr clause ...)
      (('case key <- (? any-kind?) clauses <- rest-elems)
       (list 'case-form key clauses))

      ;; (guard (var clause ...) body ...)
      (('guard guard-clause <- (? any-kind?) body <- rest-elems)
       (list 'guard-form guard-clause body))

      ;; (parameterize ((param val) ...) body ...)
      (('parameterize bindings <- (? any-kind?) body <- rest-elems)
       (list 'parameterize-form bindings body))

      ;; (set! var expr)
      (('set! target <- (? any-kind?) val <- (? any-kind?))
       (list 'set!-form target val))

      ;; (quote ...) — skip entirely
      ;; Note: malformed (quote a b ...) falls through to the generic
      ;; rule and walks the contents; the old walker skipped the entire
      ;; form unconditionally. This is safe since multi-arg quote is
      ;; invalid Scheme, but the behavior differs from the old walker.
      (('quote) (list 'quote-form))
      (('quote datum <- (? any-kind?)) (list 'quote-form))

      ;; (begin expr ...)
      (('begin body <- rest-elems)
       (list 'begin-form body))

      ;; (if test then else)
      (('if exprs <- rest-elems)
       (list 'if-form exprs))

      ;; (cond clause ...)
      (('cond clauses <- rest-elems)
       (list 'cond-form clauses))

      ;; (when test body ...)
      (('when exprs <- rest-elems)
       (list 'when-form exprs))

      ;; (unless test body ...)
      (('unless exprs <- rest-elems)
       (list 'unless-form exprs))

      ;; (and expr ...) / (or expr ...)
      (('and exprs <- rest-elems)
       (list 'and-form exprs))
      (('or exprs <- rest-elems)
       (list 'or-form exprs))

      ;; Forbidden forms
      (('define-syntax rest <- rest-elems)
       (list 'forbidden 'define-syntax rest))
      (('syntax-case rest <- rest-elems)
       (list 'forbidden 'syntax-case rest))
      (('syntax-rules rest <- rest-elems)
       (list 'forbidden 'syntax-rules rest))

      ;; Generic form — collect all elements
      ((elems <- rest-elems)
       (list 'generic elems)))

     ;; Collect remaining elements into a list
     (rest-elems
      ((e <- (? any-kind?) more <- rest-elems) (cons e more))
      (() '()))))

  ;; ---------------------------------------------------------------
  ;; Parse a list form and return its tagged structure
  ;; ---------------------------------------------------------------
  (define (classify-form elems)
    (let ((result (parse-list-elements form-parser elems)))
      (if (and (parse-result-successful? result)
               (destructurable? (parse-result-semantic-value result)))
          (parse-result-semantic-value result)
          ;; Fallback: treat as generic application
          (list 'generic elems))))

  ;; The grammar matches on the head alone. Chez has checked the shape of
  ;; a real keyword form, but once a program binds the keyword the form is
  ;; a call Chez reads as one, so dispatch would raise taking it apart
  ;; (HC-79). Such a form is walked as the call it is. So is a malformed
  ;; form inside Chez syntax that the syntax pass does not read (HC-134).
  (define (destructurable? form-desc)
    (case (car form-desc)
      ((named-let) (bindings? (caddr form-desc) 2 2))
      ((let-form letrec-form) (bindings? (cadr form-desc) 2 2))
      ((let*-form let-values-form parameterize-form) (undotted? (cadr form-desc)))
      ((do-form) (and (bindings? (cadr form-desc) 2 3)
                      (undotted? (caddr form-desc))))
      ((guard-form)
       (let ((clause (cadr form-desc)))
         (and (pair? clause) (undotted? clause) (symbol? (car clause)))))
      ((case-form) (undotted? (caddr form-desc)))
      ((cond-form case-lambda-form) (undotted? (cadr form-desc)))
      (else #t)))

  ;; Is neither x nor an element of x a list with a dotted tail? As in
  ;; bindings?, a non-pair is no fault: dispatch passes over it.
  (define (undotted? x)
    (or (not (pair? x))
        (and (list? x)
             (for-all (lambda (e) (or (not (pair? e)) (list? e))) x))))

  ;; A non-pair stays as it was: dispatch already treats it as no bindings.
  (define (bindings? bindings min-length max-length)
    (or (not (pair? bindings))
        (and (list? bindings)
             (for-all (lambda (b)
                        (and (list? b)
                             (<= min-length (length b) max-length)
                             (symbol? (car b))))
                      bindings))))

  ;; ---------------------------------------------------------------
  ;; Fused walker: threads environment, collects unbound identifiers
  ;; ---------------------------------------------------------------

  ;; Heads the grammar gives meaning to, plus the clause syntax else
  ;; and =>. A program that binds one of these is rejected: the walker
  ;; would read a call through that binding as the keyword (HC-58).
  (define keywords
    '(define lambda let letrec letrec* let* case-lambda do let-values
      case guard parameterize set! quote begin if cond when unless and
      or define-syntax syntax-case syntax-rules else =>
      quasiquote unquote unquote-splicing))

  ;; Forms that reach a name or code outside the program: #%car reads as
  ;; ($primitive car), and import can bring in anything. No program needs one
  ;; as a name, so binding one is rejected like binding a keyword (HC-121).
  ;; Other Chez syntax may be bound: walk-top's order rule covers it.
  (define reaching-forms
    '($primitive $system import import-only library top-level-program module
      include alias eval-when meta-cond define-property let-syntax
      letrec-syntax fluid-let-syntax foreign-procedure foreign-callable))

  ;; A name Chez gives syntax to. top-level-syntax? also holds for a
  ;; variable such as list.
  (define (chez-syntax? x)
    (and (symbol? x)
         (top-level-syntax? x (scheme-environment))
         (not (top-level-bound? x (scheme-environment)))))

  ;; A name with a meaning before the program runs: Chez's or the whitelist's.
  ;; A harness may put no other name in the environment it runs a program in.
  (define (outer-name? x whitelist)
    (or (memq x whitelist)
        (top-level-syntax? x (scheme-environment))
        (top-level-bound? x (scheme-environment))))

  ;; The name a (define ...) form defines, or #f.
  (define (defined-name expr)
    (and (pair? expr) (eq? (car expr) 'define) (pair? (cdr expr))
         (let* ((target (cadr expr))
                (name (if (pair? target) (car target) target)))
           (and (symbol? name) name))))

  (define (definition? expr)
    (and (pair? expr) (eq? (car expr) 'define)))

  (define (defined-names exprs)
    (filter symbol? (map defined-name exprs)))

  (define (begin-form? expr)
    (and (pair? expr) (eq? (car expr) 'begin) (list? expr)))

  (define (flatten-begins exprs)
    (apply append
           (map (lambda (e)
                  (if (begin-form? e) (flatten-begins (cdr e)) (list e)))
                exprs)))

  ;; Unbound identifiers only.
  (define (peg-collect-unbound exprs)
    (let-values (((unbound early shadowed assigned misplaced unread-templates) (peg-collect exprs '())))
      unbound))

  ;; Main entry point. Returns six deduplicated lists: the unbound
  ;; identifiers, those used before the top-level definition that would bind
  ;; them, the keywords the program binds, the whitelisted names it
  ;; assigns without binding them, the names it defines outside a body, and
  ;; quasiquote if a template has an unquote the passes do not read as code.
  (define (peg-collect exprs whitelist)
    (let ((unbound '())
          (early '())
          (shadowed '())
          (assigned '())
          (misplaced '())
          (unread-templates '())
          ;; Names defined by the top-level forms after the one being walked,
          ;; and those of them a procedure in this form may refer to.
          (later '())
          (deferrable '()))

      ;; Record a reference no binding covers. A later definition does not
      ;; license it: when this form runs, the name still means what it meant
      ;; outside the program (HC-121).
      (define (record-unbound! sym)
        (if (memq sym later)
            (set! early (cons sym early))
            (set! unbound (cons sym unbound))))

      ;; Record a set! of a name no binding covers. The other passes read a
      ;; whitelisted name as the procedure the harness supplies, so the program
      ;; may not change what it means (HC-123).
      (define (record-assigned! sym)
        (if (and (memq sym whitelist) (not (memq sym later)))
            (set! assigned (cons sym assigned))
            (record-unbound! sym)))

      ;; Extend env with names, recording any that is a keyword
      (define (bind names env)
        (for-each (lambda (n)
                    (when (or (memq n keywords) (memq n reaching-forms))
                      (set! shadowed (cons n shadowed))))
                  names)
        (append names env))

      ;; The environment of a procedure's body, which runs only when called
      (define (bind-params names env)
        (bind names (append deferrable env)))

      ;; Walk an expression. A definition is none: Chez expands (and X), (or X)
      ;; and an else clause to X itself, so a define there rebinds its name for
      ;; the forms around it, and no pass looks for one there (HC-123).
      (define (walk expr env)
        (cond
          ((definition? expr)
           (set! misplaced (cons (or (defined-name expr) 'define) misplaced))
           (walk-form expr env))
          ((begin-form? expr)
           (for-each (lambda (e) (walk e env)) (cdr expr)))
          (else (walk-form expr env))))

      ;; Walk a form that stands where a definition may
      (define (walk-form expr env)
        (cond
          ((symbol? expr)
           (unless (memq expr env)
             (record-unbound! expr)))
          ((not (pair? expr)) (values))
          ;; Data with a dotted tail, as in `(a . 1). No form is dotted, so
          ;; its elements and its tail are walked for the names in them.
          ((not (list? expr))
           (let loop ((x expr))
             (cond
               ((pair? x) (walk (car x) env) (loop (cdr x)))
               (else (walk x env)))))
          (else
           (let ((form-desc (classify-form expr)))
             (dispatch form-desc env)))))

      ;; Walk a cond or guard clause. A head of `else` and a `=>` in
      ;; (test => receiver) are syntax, so only the expressions are walked.
      (define (walk-cond-clause clause env)
        (cond
          ((eq? (car clause) 'else)
           (for-each (lambda (e) (walk e env)) (cdr clause)))
          ((and (= (length clause) 3) (eq? (cadr clause) '=>))
           (walk (car clause) env)
           (walk (caddr clause) env))
          (else
           (for-each (lambda (e) (walk e env)) clause))))

      ;; Dispatch on the classified form
      (define (dispatch form-desc env)
        (let ((tag (car form-desc)))
          (case tag
            ((define-fn)
             (let* ((sig (cadr form-desc))
                    (body-exprs (caddr form-desc))
                    (name (car sig))
                    (params (cdr sig))
                    (param-syms (extract-params params))
                    (new-env (bind-params (cons name param-syms) env)))
               (walk-body body-exprs new-env)))

            ((define-var)
             (let ((name (cadr form-desc))
                   (val (caddr form-desc)))
               (let ((new-env (bind (list name) env)))
                 (when val
                   (walk val new-env)))))

            ((lambda-form)
             (let* ((formals (cadr form-desc))
                    (body-exprs (caddr form-desc))
                    (param-syms (extract-params formals))
                    (new-env (bind-params param-syms env)))
               (walk-body body-exprs new-env)))

            ((named-let)
             (let* ((name (cadr form-desc))
                    (bindings (caddr form-desc))
                    (body-exprs (cadddr form-desc))
                    (vars (if (or (null? bindings) (not (pair? bindings))) '() (map car bindings)))
                    (vals (if (or (null? bindings) (not (pair? bindings))) '() (map cadr bindings)))
                    (new-env (bind (cons name vars) env)))
               (for-each (lambda (v) (walk v env)) vals)
               (walk-body body-exprs new-env)))

            ((let-form)
             (let* ((bindings (cadr form-desc))
                    (body-exprs (caddr form-desc)))
               (cond
                 ((or (null? bindings) (not (pair? bindings)))
                  (walk-body body-exprs env))
                 (else
                  (let* ((vars (map car bindings))
                         (vals (map cadr bindings))
                         (new-env (bind vars env)))
                    (for-each (lambda (v) (walk v env)) vals)
                    (walk-body body-exprs new-env))))))

            ((letrec-form)
             (let* ((bindings (cadr form-desc))
                    (body-exprs (caddr form-desc)))
               (if (or (null? bindings) (not (pair? bindings)))
                   (walk-body body-exprs env)
                   (let* ((vars (map car bindings))
                          (vals (map cadr bindings))
                          (new-env (bind vars env)))
                     (for-each (lambda (v) (walk v new-env)) vals)
                     (walk-body body-exprs new-env)))))

            ((let*-form)
             (let* ((bindings (cadr form-desc))
                    (body-exprs (caddr form-desc)))
               (if (or (null? bindings) (not (pair? bindings)))
                   (walk-body body-exprs env)
                   (let loop ((remaining bindings) (current-env env))
                     (if (null? remaining)
                         (walk-body body-exprs current-env)
                         (let ((binding (car remaining)))
                           (when (and (pair? binding) (pair? (cdr binding)))
                             (walk (cadr binding) current-env))
                           (let ((var (if (pair? binding) (car binding) binding)))
                             (loop (cdr remaining) (bind (list var) current-env)))))))))

            ((case-lambda-form)
             (let ((clauses (cadr form-desc)))
               (for-each
                (lambda (clause)
                  (when (and (pair? clause)
                             (or (pair? (car clause))
                                 (null? (car clause))
                                 (symbol? (car clause))))
                    (let* ((params (car clause))
                           (body (cdr clause))
                           (param-syms (extract-params params))
                           (new-env (bind-params param-syms env)))
                      (walk-body body new-env))))
                clauses)))

            ((do-form)
             (let* ((bindings (cadr form-desc))
                    (termination (caddr form-desc))
                    (body-exprs (cadddr form-desc))
                    (vars (if (or (null? bindings) (not (pair? bindings))) '() (map car bindings)))
                    (new-env (bind vars env)))
               ;; Walk init exprs in outer env
               (when (pair? bindings)
                 (for-each (lambda (binding)
                             (when (and (pair? binding) (pair? (cdr binding)))
                               (walk (cadr binding) env)))
                           bindings))
               ;; Walk step exprs in new env
               (when (pair? bindings)
                 (for-each (lambda (binding)
                             (when (and (pair? binding) (pair? (cdr binding)) (pair? (cddr binding)))
                               (walk (caddr binding) new-env)))
                           bindings))
               ;; Walk termination in new env
               (when (pair? termination)
                 (for-each (lambda (e) (walk e new-env)) termination))
               ;; Walk body in new env
               (for-each (lambda (e) (walk e new-env)) body-exprs)))

            ((let-values-form)
             (let* ((bindings (cadr form-desc))
                    (body-exprs (caddr form-desc)))
               (if (or (null? bindings) (not (pair? bindings)))
                   (walk-body body-exprs env)
                   (let* ((vars (apply append
                                       (map (lambda (binding)
                                              (if (pair? binding)
                                                  (extract-params (car binding))
                                                  '()))
                                            bindings)))
                          (new-env (bind vars env)))
                     (for-each (lambda (binding)
                                 (when (and (pair? binding) (pair? (cdr binding)))
                                   (walk (cadr binding) env)))
                               bindings)
                     (walk-body body-exprs new-env)))))

            ((case-form)
             (let ((key (cadr form-desc))
                   (clauses (caddr form-desc)))
               (walk key env)
               (for-each (lambda (clause)
                           (when (pair? clause)
                             (for-each (lambda (e) (walk e env)) (cdr clause))))
                         clauses)))

            ((guard-form)
             (let* ((guard-clause (cadr form-desc))
                    (body-exprs (caddr form-desc))
                    (var (car guard-clause))
                    (clauses (cdr guard-clause))
                    (new-env (bind (list var) env)))
               (for-each
                (lambda (clause)
                  (when (pair? clause)
                    (walk-cond-clause clause new-env)))
                clauses)
               (walk-body body-exprs env)))

            ((parameterize-form)
             (let* ((bindings (cadr form-desc))
                    (body-exprs (caddr form-desc)))
               (when (pair? bindings)
                 (for-each (lambda (binding)
                             (when (pair? binding)
                               (for-each (lambda (e) (walk e env)) binding)))
                           bindings))
               (walk-body body-exprs env)))

            ((set!-form)
             (let ((target (cadr form-desc))
                   (val (caddr form-desc)))
               (when (symbol? target)
                 (unless (memq target env)
                   (record-assigned! target)))
               (walk val env)))

            ((quote-form) (values))

            ((begin-form)
             (walk-body (cadr form-desc) env))

            ((if-form when-form unless-form and-form or-form)
             (for-each (lambda (e) (walk e env)) (cadr form-desc)))

            ((cond-form)
             (for-each
              (lambda (clause)
                (when (pair? clause)
                  (walk-cond-clause clause env)))
              (cadr form-desc)))

            ((forbidden)
             (let ((head (cadr form-desc))
                   (rest (caddr form-desc)))
               (record-unbound! head)
               ;; Scan subforms for more forbidden heads
               (for-each (lambda (e)
                           (when (and (pair? e)
                                      (memq (car e) '(define-syntax syntax-case syntax-rules)))
                             (walk e env)))
                         rest)))

            ((generic)
             (let ((elems (cadr form-desc)))
               (when (and (eq? (car elems) 'quasiquote)
                          (exists unread-template? (cdr elems)))
                 (set! unread-templates (cons 'quasiquote unread-templates))))
             (for-each (lambda (e) (walk e env)) (cadr form-desc))))))

      ;; Walk a body, whose definitions are one mutually visible scope
      (define (walk-body exprs env)
        (let ((body-env (append (defined-names exprs) env)))
          (for-each (lambda (e) (walk-form e body-env)) exprs)))

      ;; Walk top-level forms in the order Chez evaluates them, so a form sees
      ;; the definitions up to its own. A name only the program has may also be
      ;; used in the body of an earlier procedure, as mutual recursion needs.
      ;; An outer name may not: Chez binds that use to the outer meaning. after
      ;; holds the forms that follow the begin these came from.
      (define (walk-top exprs env after)
        (unless (null? exprs)
          (let* ((form (car exprs))
                 (rest (append (cdr exprs) after))
                 (form-env (append (defined-names (list form)) env)))
            (cond
              ((begin-form? form)
               (walk-top (cdr form) form-env rest))
              (else
               (set! later (defined-names (flatten-begins rest)))
               (set! deferrable
                     (filter (lambda (n) (not (outer-name? n whitelist)))
                             (defined-names rest)))
               (walk-form form form-env)))
            (walk-top (cdr exprs) form-env after))))

      ;; Extract parameter symbols from formals
      (define (extract-params params)
        (cond
          ((null? params) '())
          ((symbol? params) (list params))
          ((pair? params)
           (cons (car params) (extract-params (cdr params))))
          (else '())))

      ;; Run the walker
      (walk-top exprs '() '())

      ;; Return the deduplicated lists
      (values (deduplicate unbound) (deduplicate early) (deduplicate shadowed)
              (deduplicate assigned) (deduplicate misplaced)
              (deduplicate unread-templates))))

  ;; Is template x one the passes would misread? At its root ,@y is data, since
  ;; Chez splices only into a list, so an unquote inside y is still code.
  (define (unread-template? x)
    (or (and (pair? x) (eq? (car x) 'unquote-splicing))
        (unread-hole? x)))

  ;; Does template x have an unquote that a pass would not read as code? Chez
  ;; runs every one, but this walker and termination analysis read a template
  ;; as a call. That finds the code in a plain list and nowhere else: a vector,
  ;; a box and a dotted list are data to them, and a list headed by syntax, as
  ;; in `(quote ,(f)) or `(if (= n 0) 1 ,(f n)), is read by the meaning of its
  ;; head (HC-134).
  (define (unread-hole? x)
    (cond
      ((not (pair? x)) (hole? x))
      ((not (list? x)) (hole? x))
      ((and (memq (car x) '(unquote unquote-splicing)) (= (length x) 2)) #f)
      ((or (memq (car x) keywords) (chez-syntax? (car x))) (hole? x))
      (else
       (let loop ((rest x))
         (cond
           ((null? rest) #f)
           ;; `(1 . ,x) reads as (1 unquote x). Under a symbol that would be
           ;; a call with x in the wrong place, maybe a callback's.
           ((and (eq? (car rest) 'unquote) (= (length rest) 2)) (symbol? (car x)))
           ;; `(1 . `,x) reads as (1 quasiquote (unquote x)). Chez nests there,
           ;; and not in `(1 quasiquote ,x 3), but two passes nest in both (HC-146).
           ((eq? (car rest) 'quasiquote) (hole? rest))
           ;; Chez runs x in `(1 quote ,x 3), but passes that recurse on the cdr
           ;; take the tail (quote ,x 3) for quoted data (HC-147).
           ((eq? (car rest) 'quote) (hole? rest))
           (else (or (unread-hole? (car rest)) (loop (cdr rest)))))))))

  ;; The unquoted expressions of a template that is not unread-template?.
  (define (template-code x)
    (cond
      ((not (pair? x)) '())
      ((and (memq (car x) '(unquote unquote-splicing)) (list? x) (= (length x) 2))
       (list (cadr x)))
      (else (append (template-code (car x)) (template-code (cdr x))))))

  ;; Does datum x have an unquote anywhere in it?
  (define (hole? x)
    (cond
      ((pair? x) (or (hole? (car x)) (hole? (cdr x))))
      ((vector? x) (exists hole? (vector->list x)))
      ((box? x) (hole? (unbox x)))
      (else (and (memq x '(unquote unquote-splicing)) #t))))

  ;; Remove duplicates from a list of symbols
  (define (deduplicate syms)
    (let loop ((remaining syms) (seen '()) (result '()))
      (if (null? remaining)
          (reverse result)
          (let ((s (car remaining)))
            (if (memq s seen)
                (loop (cdr remaining) seen result)
                (loop (cdr remaining) (cons s seen) (cons s result)))))))
)
