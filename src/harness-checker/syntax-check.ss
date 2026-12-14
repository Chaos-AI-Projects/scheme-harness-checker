;; syntax-check.ss
;; Rejects a program that Chez Scheme's expander rejects, before any other
;; pass walks it (HC-71). The passes assume well-formed forms: a named let
;; whose bindings were a let form made the whitelist walker raise "car: let
;; is not a pair", and (define) alone made it loop forever.
;;
;; Each top-level form is expanded, never evaluated, in an environment that
;; holds only the core forms the passes give meaning to. define-syntax,
;; let-syntax and syntax-rules are not in it, so a program's transformer is
;; a call to an unbound name and none of the program's code runs. Unbound
;; names are left to the whitelist pass.

(library (harness-checker syntax-check)
  (export check-syntax
          malformed-form-message
          malformed-form-form)
  (import (chezscheme))

  ;; A form the expander rejected, with Chez's message.
  (define-record-type malformed-form
    (fields message form))

  ;; The syntactic names in data/minimal-safe.txt are all among these.
  (define core-forms
    '(define lambda let letrec letrec* let* case-lambda do let-values
      case guard parameterize set! quote begin if cond when unless and
      or else =>))

  ;; Mutable, so expanding a top-level define is allowed.
  (define (expansion-environment)
    (copy-environment
     (environment (cons* 'only '(chezscheme) core-forms))
     #t))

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

  ;; One malformed-form per top-level form the expander rejects, in order.
  ;; library is not a core form, so a library's body forms are checked as
  ;; top-level forms rather than expanded as the arguments of a call.
  (define (check-syntax exprs)
    (let ((env (expansion-environment)))
      (let loop ((remaining exprs) (errors '()))
        (if (null? remaining)
            (reverse errors)
            (let ((form (car remaining)))
              (loop (cdr remaining)
                    (cond
                     ((cyclic? form)
                      (cons (make-malformed-form "cyclic datum" form) errors))
                     ((library-body form)
                      => (lambda (body)
                           (append (reverse (check-syntax body)) errors)))
                     ((and (pair? form) (eq? (car form) 'library))
                      (cons (make-malformed-form "invalid syntax" form) errors))
                     (else
                      (guard (e ((syntax-violation? e)
                                 (cons (make-malformed-form
                                        (condition-message e)
                                        (syntax->datum (syntax-violation-form e)))
                                       errors)))
                        (expand form env)
                        errors)))))))))
)
