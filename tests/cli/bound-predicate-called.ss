;; HC-85: predicate, an auxiliary keyword, bound and called.
(define (filter-by predicate lst)
  (if (null? lst) (quote ())
      (if (predicate (car lst)) (cons (car lst) (filter-by predicate (cdr lst)))
          (filter-by predicate (cdr lst)))))
