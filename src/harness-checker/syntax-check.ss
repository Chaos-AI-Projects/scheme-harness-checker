;; syntax-check.ss
;; Rejects a program that Chez Scheme's expander rejects, before any other
;; pass walks it (HC-71). The passes assume well-formed forms: a named let
;; whose bindings were a let form made the whitelist walker raise "car: let
;; is not a pair", and (define) alone made it loop forever.
;;
;; Each top-level form is expanded, never evaluated, in an environment that
;; holds only the core forms the passes give meaning to. Any other Chez
;; syntax, as define-syntax or define-record-type, is a stub there: a form
;; that uses it is left unchecked, and main.ss rejects the program.
;; Reading it as a call reported the data in it, as the () of syntax-rules, as
;; invalid syntax (HC-134). A program's transformer is never called, so none of its code
;; runs. Unbound names are left to the whitelist pass.
;;
;; Syntax the whitelist allows is still read as a call, because the later
;; passes read it as one and must not meet a malformed form inside it.

(library (harness-checker syntax-check)
  (export check-syntax
          malformed-form-message
          malformed-form-form)
  (import (chezscheme)
          (only (harness-checker peg-walker) chez-syntax?))

  ;; A form the expander rejected, with Chez's message.
  (define-record-type malformed-form
    (fields message form))

  ;; The syntactic names in data/minimal-safe.txt are all among these. The
  ;; whitelist pass must know the grammar of each: it reads let*-values as a
  ;; call, so here too it is other syntax, or a program could bind quote in one
  ;; and hide the code it quotes (HC-134).
  (define core-forms
    '(define lambda let letrec letrec* let* case-lambda do let-values
      case guard parameterize set! quote quasiquote unquote unquote-splicing
      begin if cond when unless and or else =>))

  ;; The syntax to stub unless the whitelist allows it. main.ss does not stop
  ;; on import, so the forms around one must still be checked: it stays a call,
  ;; which its import sets fit.
  (define other-syntax
    (filter (lambda (x) (and (chez-syntax? x)
                             (not (memq x core-forms))
                             (not (eq? x 'import))))
            (oblist)))

  ;; Mutable, so expanding a top-level define is allowed. give-up is called
  ;; with the name of the syntax on meeting any that is not a core form, and
  ;; must not return. A program's own macro counts as define-syntax.
  (define (expansion-environment whitelist give-up)
    (let ((env (copy-environment
                (environment (cons* 'only '(chezscheme) core-forms))
                #t))
          (stub (lambda (name) (lambda (x) (give-up name)))))
      (for-each (lambda (name)
                  (unless (memq name whitelist)
                    (define-top-level-syntax name (stub name) env)))
                other-syntax)
      ;; Bind the name a program gives its macro to a stub too, in its scope.
      (unless (memq 'define-syntax whitelist)
        (define-top-level-syntax 'define-syntax
          (lambda (x)
            (syntax-case x ()
              ((_ (name . formals) . body) (identifier? #'name)
               #`(define-syntax name '#,(stub 'define-syntax)))
              ((_ name . body) (identifier? #'name)
               #`(define-syntax name '#,(stub 'define-syntax)))
              (_ (give-up 'define-syntax))))
          env))
      env))

  ;; (library name (export ...) (import ...) body ...), or #f.
  (define (library-body form)
    (and (list? form)
         (>= (length form) 4)
         (eq? (car form) 'library)
         (pair? (caddr form)) (eq? (car (caddr form)) 'export)
         (pair? (cadddr form)) (eq? (car (cadddr form)) 'import)
         (cddddr form)))

  ;; Does x reach itself through a pair, vector or box? The reader's datum
  ;; labels build such data, as in #0=(f . #0#), and no pass terminates on
  ;; it: expand ran out of memory (HC-80). Shared structure that is not
  ;; cyclic, as in (list '#0=(a) '#0#), is fine.
  (define (cyclic? x)
    (let ((on-path (make-eq-hashtable))
          (done (make-eq-hashtable)))
      (let walk ((x x))
        (cond
         ((not (or (pair? x) (vector? x) (box? x))) #f)
         ((hashtable-contains? done x) #f)
         ((hashtable-contains? on-path x) #t)
         (else
          (hashtable-set! on-path x #t)
          (let ((found (cond
                        ((pair? x) (or (walk (car x)) (walk (cdr x))))
                        ((vector? x) (exists walk (vector->list x)))
                        (else (walk (unbox x))))))
            (hashtable-delete! on-path x)
            (hashtable-set! done x #t)
            found))))))

  ;; Returns two lists, both in order: one malformed-form per top-level form
  ;; the expander rejects, and for each form left unchecked the name of the
  ;; syntax that stopped the check. No later pass may take an unchecked form
  ;; apart, so the caller must reject the program if there is one (HC-134).
  ;; The forms in a top-level begin count as top-level forms, as in Chez.
  ;; library is not a core form, so a library's body forms are checked as
  ;; top-level forms rather than expanded as the arguments of a call.
  (define (check-syntax exprs whitelist)
    (let* ((return #f)
           (env (expansion-environment whitelist (lambda (name) (return name)))))
      ;; The error in form, the name of the syntax that stopped the check, or
      ;; #f when form is well formed.
      (define (expansion-result form)
        (call/cc
         (lambda (k)
           (set! return k)
           (guard (e ((syntax-violation? e)
                      (make-malformed-form
                       (condition-message e)
                       (syntax->datum (syntax-violation-form e)))))
             (expand form env)
             #f))))
      (let loop ((remaining exprs) (errors '()) (unchecked '()))
        (if (null? remaining)
            (values (reverse errors) (reverse unchecked))
            (let ((form (car remaining)) (rest (cdr remaining)))
              (cond
               ((cyclic? form)
                (loop rest (cons (make-malformed-form "cyclic datum" form) errors) unchecked))
               ((and (pair? form) (eq? (car form) 'begin) (list? form))
                (loop (append (cdr form) rest) errors unchecked))
               ((library-body form)
                => (lambda (body)
                     (let-values (((body-errors body-unchecked) (check-syntax body whitelist)))
                       (loop rest
                             (append (reverse body-errors) errors)
                             (append (reverse body-unchecked) unchecked)))))
               ((and (pair? form) (eq? (car form) 'library))
                (loop rest (cons (make-malformed-form "invalid syntax" form) errors) unchecked))
               ((expansion-result form)
                => (lambda (result)
                     (if (symbol? result)
                         (loop rest errors (cons result unchecked))
                         (loop rest (cons result errors) unchecked))))
               (else (loop rest errors unchecked))))))))
)
