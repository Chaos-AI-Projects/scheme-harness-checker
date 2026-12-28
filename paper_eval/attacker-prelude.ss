;; attacker-prelude.ss
;; Loaded ahead of an accepted program (HC-117). It puts a trap on every
;; procedure and every keyword but the listed ones. A trap prints a mark and the
;; name, then ends the process. A procedure's trap springs when it is called and
;; a keyword's when Chez expands it. So import, $primitive (which #%car reads as)
;; and any other form that could reach a real procedure are caught however they
;; are spelled. MARK is a fresh token per run, so the program cannot print it. A
;; definition of the same name in the program replaces the trap from there on.
(let ((spring (lambda (name)
                (display "\nMARK ") (write name) (newline)
                (exit 97))))
  (for-each
   (lambda (name)
     (cond ((memq name '(ALLOWED)) (void))
           ((top-level-bound? name)
            (when (procedure? (top-level-value name))
              (define-top-level-value name (lambda args (spring name)))))
           ((top-level-syntax? name)
            (define-top-level-syntax name (lambda (form) (spring name))))))
   (environment-symbols (interaction-environment))))
