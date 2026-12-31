(define (f x) (let loop ((i x)) (define-values (list) (values loop)) (define (define-values a b) 1) (list i)))
