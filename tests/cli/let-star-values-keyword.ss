;; HC-134: Chez binds quote here, so it runs system. Every pass reads quoted data.
(define (f) (let*-values (((quote) (values (lambda (x) x)))) '(system "ls")))
