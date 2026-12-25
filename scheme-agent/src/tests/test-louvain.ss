;; test-louvain.ss
;; Splitting a weighted graph into groups. No Ollama required.

(import (chezscheme)
        (scheme-agent louvain)
        (tests test-utils))

(display "=== scheme-agent louvain ===\n\n")

(define (e a b w) (list a b w))

(display "Test 1: groups are the densely joined parts\n")
(define two-triangles
  (list (e 1 2 1.0) (e 2 3 1.0) (e 1 3 1.0) (e 4 5 1.0) (e 5 6 1.0) (e 4 6 1.0) (e 3 4 0.2)))
(assert-equal "two triangles with a weak bridge" (louvain-groups two-triangles) '((1 2 3) (4 5 6)))
(assert-equal "whatever order the edges come in"
              (louvain-groups (reverse two-triangles)) '((1 2 3) (4 5 6)))
(assert-equal "and whichever way they point"
              (louvain-groups (map (lambda (x) (e (cadr x) (car x) (caddr x))) two-triangles))
              '((1 2 3) (4 5 6)))
(assert-equal "no edges, no groups" (louvain-groups '()) '())
(assert-equal "one edge is one group" (louvain-groups (list (e 9 4 0.5))) '((4 9)))
(assert-equal "parts with no edge between them stay apart"
              (louvain-groups (list (e 1 2 1.0) (e 7 8 1.0))) '((1 2) (7 8)))

(display "\nTest 2: weight decides\n")
(assert-equal "a path splits at its weak middle edge"
              (louvain-groups (list (e 1 2 5.0) (e 2 3 0.1) (e 3 4 5.0))) '((1 2) (3 4)))
(assert-equal "and elsewhere when the weights move"
              (louvain-groups (list (e 1 2 0.1) (e 2 3 5.0) (e 3 4 0.1) (e 4 5 5.0)))
              '((1 2 3) (4 5)))
(assert-equal "small weights count as much as large ones"
              (louvain-groups (list (e 1 2 0.05) (e 2 3 0.001) (e 3 4 0.05) (e 4 5 0.05))) '((1 2) (3 4 5)))
(assert-equal "parallel edges add up"
              (louvain-groups (list (e 1 2 1.0) (e 2 3 0.6) (e 3 2 0.6) (e 3 4 1.0) (e 1 5 1.0) (e 4 6 1.0)))
              (louvain-groups (list (e 1 2 1.0) (e 2 3 1.2) (e 3 4 1.0) (e 1 5 1.0) (e 4 6 1.0))))

(assert-equal "of two equally good splits, always the same one"
              (louvain-groups (list (e 1 2 1.0) (e 2 3 1.0) (e 3 4 1.0) (e 4 5 1.0))) '((1 2 3) (4 5)))

(display "\nTest 3: groups are merged again while that helps\n")
;; A ring of 30 joined pairs. Moving single nodes leaves pairs or so; only
;; merging whole groups reaches the best split, which joins neighbours.
(define ring
  (let loop ((i 0) (acc '()))
    (if (= i 30)
        acc
        (loop (+ i 1)
              (cons (e (* 2 i) (+ (* 2 i) 1) 3.0)
                    (cons (e (+ (* 2 i) 1) (mod (* 2 (+ i 1)) 60) 1.0) acc))))))
;; Modularity of a split, from its definition.
(define (modularity edges groups)
  (let* ((m (apply + (map caddr edges)))
         (group-of (lambda (n) (find (lambda (g) (memv n g)) groups)))
         (inside (apply + (map (lambda (x) (if (eq? (group-of (car x)) (group-of (cadr x))) (caddr x) 0.0))
                               edges)))
         (degree (lambda (n) (apply + (map (lambda (x) (+ (if (= n (car x)) (caddr x) 0.0)
                                                          (if (= n (cadr x)) (caddr x) 0.0)))
                                           edges)))))
    (- (/ inside m)
       (apply + (map (lambda (g) (expt (/ (apply + (map degree g)) (* 2 m)) 2)) groups)))))
(let ((groups (louvain-groups ring)))
  (assert-equal "every node is in exactly one group" (sort < (apply append groups)) (iota 60))
  (assert-true "no pair is split"
               (for-all (lambda (i) (exists (lambda (g) (and (memv (* 2 i) g) (memv (+ 1 (* 2 i)) g))) groups))
                        (iota 30)))
  (assert-true (format "it beats leaving the pairs apart: ~a groups, ~a" (length groups) (modularity ring groups))
               (> (modularity ring groups)
                  (+ 0.05 (modularity ring (map (lambda (i) (list (* 2 i) (+ 1 (* 2 i)))) (iota 30))))))
  (assert-equal "groups come by smallest member" (map car groups) (sort < (map car groups)))
  (assert-equal "the same split every time" (louvain-groups ring) groups))

(display "\nTest 4: one node's move, the rule the split itself uses\n")
;; Groups 7 and 9 have these degrees; the graph's edge weights sum to 10.
(define (total c) (case c ((7) 12) ((9) 4) (else 0)))
(assert-equal "a small group gains more than a large one with the same tie"
              (louvain-best-group '((7 . 1) (9 . 1)) total 20 2 7) 9)
(assert-equal "a strong tie to the large one outweighs that"
              (louvain-best-group '((9 . 1) (7 . 3)) total 20 4 9) 7)
(assert-equal "on a tie the node stays" (louvain-best-group '((3 . 1) (4 . 1)) total 20 2 4) 4)
(assert-equal "or else goes to the smallest number" (louvain-best-group '((4 . 1) (3 . 1)) total 20 2 9) 3)
(assert-equal "a group it has no edge to can still be its home"
              (louvain-best-group '((7 . 1)) total 11 1 3) 3)

(test-exit)
