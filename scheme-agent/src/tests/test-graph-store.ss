;; test-graph-store.ss
;; Tests for (scheme-agent graph-store), the graph memory:
;; nodes, edges, FTS5 search over descriptions,
;; the weight of a follows edge and spreading. Pure Scheme, no Ollama required.

(import (chezscheme)
        (scheme-agent graph-store)
        (scheme-agent sqlite)
        (scheme-agent louvain)
        (tests test-utils))

(define (remove-db path)
  (for-each (lambda (p) (when (file-exists? p) (delete-file p)))
            (list path (string-append path "-wal") (string-append path "-shm"))))

(define path "/tmp/scheme-agent-graph-store-test.db")
(define day 86400)
(define t0 1800000000)

(define (now) (time-second (current-time)))

(define (close? a b) (< (abs (- a b)) 1e-9))

(define (ids hits) (map car hits))

(define (score-of id hits)
  (let ((p (assv id hits))) (and p (cdr p))))

(define (edge-count g)
  (vector-ref (car (sqlite-query (graph-store-db g) "SELECT count(*) FROM edge" '())) 0))

(display "=== scheme-agent graph-store tests ===\n\n")
(remove-db path)

(let ((g (make-graph-store path)))

  (display "Test 1: add-node returns increasing ids and get reads the node back\n")
  (let* ((a (graph-store-add-node! g "input" "What port does the spare Ollama use?" t0))
         (b (graph-store-add-node! g "reply" "It listens on 22222." (+ t0 5)))
         (n (graph-store-get g a)))
    (assert-equal "second id follows the first" b (+ a 1))
    (assert-equal "id" (graph-node-id n) a)
    (assert-equal "kind" (graph-node-kind n) "input")
    (assert-equal "body" (graph-node-body n) "What port does the spare Ollama use?")
    (assert-equal "short body is its own description"
                  (graph-node-description n) "What port does the spare Ollama use?")
    (assert-equal "short body needs no description" (graph-node-pending? n) #f)
    (assert-equal "time is the one passed" (graph-node-at n) t0)
    (assert-equal "unknown id reads #f" (graph-store-get g 999) #f)
    (assert-equal "count" (graph-store-count g) 2)
    (assert-true "time defaults to now"
                 (<= (abs (- (graph-node-at (graph-store-get g (graph-store-add-node! g "note" "x")))
                             (now)))
                     5)))

  (display "\nTest 2: each node follows the node written before it\n")
  (assert-equal "the second node follows the first" (and (graph-store-edge-weight g 2 1 "follows") #t) #t)
  (assert-equal "the third follows the second" (and (graph-store-edge-weight g 3 2 "follows") #t) #t)
  (assert-equal "no follows edge skips a node" (graph-store-edge-weight g 3 1 "follows") #f)
  (assert-equal "follows points backwards only" (graph-store-edge-weight g 1 2 "follows") #f)
  (assert-equal "two follows edges for three nodes" (edge-count g) 2)

  (display "\nTest 3: newest lists ids newest first\n")
  (assert-equal "newest 2" (graph-store-newest g 2) '(3 2))
  (assert-equal "newest more than exist" (graph-store-newest g 10) '(3 2 1))
  (assert-equal "newest 1" (graph-store-newest g 1) '(3))
  (assert-equal "newest 0" (graph-store-newest g 0) '())
  (assert-equal "newest of a negative count" (graph-store-newest g -1) '()))
(remove-db path)

(display "\nTest 4: a body over the limit gets a stand-in description until one is set\n")
(let* ((g (make-graph-store path))
       (limit graph-description-limit)
       (exact (make-string limit #\a))
       (long (string-append (make-string limit #\b) "TAILWORD"))
       (e (graph-store-add-node! g "tool_result" exact))
       (l (graph-store-add-node! g "tool_result" long)))
  (assert-equal "the limit is 1000" limit 1000)
  (assert-equal "a body of exactly the limit is its own description"
                (graph-node-description (graph-store-get g e)) exact)
  (assert-equal "a body of exactly the limit is not pending"
                (graph-node-pending? (graph-store-get g e)) #f)
  (assert-equal "a longer body keeps its whole body"
                (graph-node-body (graph-store-get g l)) long)
  (assert-equal "its stand-in is the first 1000 characters"
                (graph-node-description (graph-store-get g l)) (make-string limit #\b))
  (assert-equal "it is pending" (graph-node-pending? (graph-store-get g l)) #t)
  (assert-equal "pending lists it" (graph-store-pending g) (list l))
  (assert-equal "words past the stand-in are not searchable yet"
                (graph-store-search g "TAILWORD" 5) '())
  (assert-equal "set-description! returns #t" (graph-store-set-description! g l "port listing for TAILWORD") #t)
  (assert-equal "the description is replaced"
                (graph-node-description (graph-store-get g l)) "port listing for TAILWORD")
  (assert-equal "the body is untouched" (graph-node-body (graph-store-get g l)) long)
  (assert-equal "it is no longer pending" (graph-node-pending? (graph-store-get g l)) #f)
  (assert-equal "pending is empty" (graph-store-pending g) '())
  (assert-equal "search reads the new description" (ids (graph-store-search g "TAILWORD" 5)) (list l))
  (assert-equal "search no longer reads the stand-in" (graph-store-search g "bbbb" 5) '())
  (assert-equal "set-description! on an unknown id returns #f"
                (graph-store-set-description! g 999 "x") #f)
  (assert-raises "a description over the limit is refused"
                 (lambda () (graph-store-set-description! g l (make-string (+ limit 1) #\c))))
  (assert-equal "a description of exactly the limit is accepted"
                (graph-store-set-description! g l (make-string limit #\c)) #t)
  (assert-raises "a blank description is refused"
                 (lambda () (graph-store-set-description! g l "  ")))
  (assert-equal "a description with one leading space is not blank"
                (graph-store-set-description! g l " x") #t))
(remove-db path)

(display "\nTest 5: kinds are checked\n")
(let ((g (make-graph-store path)))
  (assert-equal "node kinds"
                graph-node-kinds '("input" "reasoning" "tool_call" "tool_result" "reply" "note"))
  (assert-equal "edge kinds"
                graph-edge-kinds '("follows" "triggered_by" "result_of" "related" "recalled" "revises"))
  (for-each (lambda (k) (graph-store-add-node! g k "body")) graph-node-kinds)
  (assert-equal "every node kind is accepted" (graph-store-count g) 6)
  (assert-raises "an unknown node kind is refused"
                 (lambda () (graph-store-add-node! g "session" "x")))
  (assert-equal "a refused node writes nothing" (graph-store-count g) 6)
  (for-each (lambda (k) (graph-store-add-edge! g 6 1 k 1.0)) graph-edge-kinds)
  (assert-raises "an unknown edge kind is refused"
                 (lambda () (graph-store-add-edge! g 6 1 "likes" 1.0)))
  (assert-raises "an edge to a missing node is refused"
                 (lambda () (graph-store-add-edge! g 6 999 "related" 1.0)))
  (assert-raises "an edge from a missing node is refused"
                 (lambda () (graph-store-add-edge! g 999 6 "related" 1.0)))
  (assert-raises "a zero weight is refused"
                 (lambda () (graph-store-add-edge! g 6 2 "related" 0)))
  (assert-raises "a negative weight is refused"
                 (lambda () (graph-store-add-edge! g 6 2 "related" -1.0)))
  (graph-store-add-edge! g 6 3 "related" 2.0)
  (assert-raises "a zero weight on an existing edge is refused"
                 (lambda () (graph-store-add-edge! g 6 3 "related" 0)))
  (assert-raises "a negative weight on an existing edge is refused, though the sum is positive"
                 (lambda () (graph-store-add-edge! g 6 3 "related" -1.0)))
  (assert-raises "a weight that is not a number is refused"
                 (lambda () (graph-store-add-edge! g 6 3 "related" "1")))
  (assert-raises "the table itself refuses a zero weight"
                 (lambda () (sqlite-run (graph-store-db g)
                              "INSERT INTO edge (src, dst, kind, weight, at) VALUES (6, 4, 'related', 0, 0)"
                              '())))
  (assert-raises "a node time that is not a number is refused"
                 (lambda () (graph-store-add-node! g "note" "z" "yesterday")))
  (assert-equal "a refused time writes nothing" (graph-store-count g) 6)
  (assert-raises "an edge time that is not a number is refused"
                 (lambda () (graph-store-add-edge! g 6 2 "related" 1.0 "yesterday")))
  (assert-raises "an edge from a node to itself is refused"
                 (lambda () (graph-store-add-edge! g 6 6 "related" 1.0))))
(remove-db path)

;; The weight of the follows edge between two nodes recorded at these times.
(define (follows-weight at1 at2)
  (let ((g (make-graph-store ":memory:")))
    (graph-store-add-node! g "input" "a" at1)
    (graph-store-add-node! g "input" "b" at2)
    (let ((w (graph-store-edge-weight g 2 1 "follows")))
      (sqlite-close (graph-store-db g))
      w)))

(define (two-places w) (/ (round (* 100 w)) 100))

(display "\nTest 6: a follows edge weighs less the longer the time between its two steps\n")
(for-each
 (lambda (c)
   (assert-equal (format "steps ~a s apart" (car c))
                 (two-places (follows-weight t0 (+ t0 (car c)))) (cdr c)))
 (list '(0 . 1.0) '(60 . 0.98) '(600 . 0.82) '(3600 . 0.5) (cons day 0.18)
       (cons (* 7 day) 0.12) (cons (* 30 day) 0.1) (cons (* 365 day) 0.07)))
(assert-equal "no gap is exactly 1" (follows-weight t0 t0) 1.0)
(assert-equal "an hour is exactly a half" (follows-weight t0 (+ t0 3600)) 0.5)
(assert-equal "a node dated before the last one: the same gap"
              (follows-weight t0 (- t0 3600)) 0.5)
(let ((g (make-graph-store path)))
  (graph-store-add-node! g "input" "a" t0)
  (graph-store-add-node! g "input" "b" (+ t0 3600))
  (graph-store-set-groups! g '((1 2)))                        ; summary 3, dated now
  (graph-store-add-node! g "input" "c" (+ t0 7200))
  (assert-equal "the gap is to the step before, not to a summary"
                (graph-store-edge-weight g 4 2 "follows") 0.5)
  (assert-equal "a later step leaves the edges before it as they were"
                (graph-store-edge-weight g 2 1 "follows") 0.5))
(remove-db path)

(let ((g (make-graph-store ":memory:")))
  (assert-raises "a time without end is refused, for no later step could follow it"
                 (lambda () (graph-store-add-node! g "input" "a" +inf.0)))
  (assert-equal "and writes nothing" (graph-store-count g) 0))

(display "\nTest 7: adding an existing edge adds to its weight and dates it by the later time\n")
(let ((g (make-graph-store path)))
  (graph-store-add-node! g "input" "a" t0)
  (graph-store-add-node! g "input" "b" t0)
  (for-each
   (lambda (kind)
     (define (row)
       (vector->list (car (sqlite-query (graph-store-db g)
                            "SELECT weight, at FROM edge WHERE kind = ?" (list kind)))))
     (unless (string=? kind "follows") (graph-store-add-edge! g 2 1 kind 1.0 t0))
     (assert-equal (string-append "a " kind " edge") (row) (list 1.0 t0))
     (graph-store-add-edge! g 2 1 kind 2.0 (+ t0 (* 365 day)))
     (assert-equal (string-append "a year on, a " kind " edge adds up and takes the new time")
                   (row) (list 3.0 (+ t0 (* 365 day)))))
   (remove "revises" graph-edge-kinds))
  (graph-store-add-edge! g 2 1 "recalled" 1.0 t0)
  (assert-equal "another kind on the same pair is left alone"
                (graph-store-edge-weight g 2 1 "related") 3.0)
  (graph-store-add-edge! g 2 1 "related" 1.0 (- t0 day))
  (assert-equal "an earlier time adds weight and does not move the edge back"
                (map vector->list
                     (sqlite-query (graph-store-db g) "SELECT weight, at FROM edge WHERE kind = 'related'" '()))
                (list (list 4.0 (+ t0 (* 365 day))))))
(remove-db path)

(display "\nTest 8: search reads descriptions by keyword, best bm25 first\n")
(let* ((g (make-graph-store path))
       (a (graph-store-add-node! g "note" "Ollama spare instance listens on port 22222"))
       (b (graph-store-add-node! g "note" "The archive syncs to larkspur"))
       (c (graph-store-add-node! g "note" "Ollama Ollama Ollama runs models"))
       (hits (graph-store-search g "Ollama" 10)))
  (assert-equal "only matching nodes" (sort < (ids hits)) (list a c))
  (assert-equal "denser match ranks first" (car (ids hits)) c)
  (assert-true "scores are positive" (for-all (lambda (h) (> (cdr h) 0)) hits))
  (assert-true "scores are best first" (>= (cdar hits) (cdadr hits)))
  (assert-equal "k limits hits" (length (graph-store-search g "Ollama" 1)) 1)
  (assert-equal "k of 0, no hits" (graph-store-search g "Ollama" 0) '())
  (assert-equal "negative k, no hits" (graph-store-search g "Ollama" -1) '())
  (assert-equal "any word matches" (sort < (ids (graph-store-search g "larkspur 22222" 10)))
                (list a b))
  (assert-equal "no words, no hits" (graph-store-search g "   " 10) '())
  (assert-equal "FTS syntax is quoted, not run" (graph-store-search g "\"NEAR(\" OR *" 10) '()))
(remove-db path)

(display "\nTest 9: spread walks edges both ways, each hop scaling by w / (1 + w)\n")
;; Edges: 1-2 weight 4 (factor 0.8), 3-2 weight 2 (factor 2/3),
;; 3-4 weight 2 (factor 2/3), 1-5 weight 1 (factor 1/2). Node 6 is alone.
;; A unit edge halves the score; a strong edge never
;; lifts a node above the node it was reached from.
(let ((g (make-graph-store path)))
  (for-each (lambda (i) (graph-store-add-node! g "note" (format "n~a" i) t0)) '(1 2 3 4 5 6))
  ;; Drop the automatic follows chain so only the hand-made edges count.
  (sqlite-run (graph-store-db g) "DELETE FROM edge" '())
  (graph-store-add-edge! g 1 2 "related" 4.0 t0)
  (graph-store-add-edge! g 3 2 "related" 2.0 t0)
  (graph-store-add-edge! g 3 4 "related" 2.0 t0)
  (graph-store-add-edge! g 1 5 "related" 1.0 t0)
  (let ((hits (graph-store-spread g (list (cons 1 10.0)) 2)))
    (assert-true "the seed keeps its score, not the 6.4 walked back to it"
                 (close? (score-of 1 hits) 10.0))
    (assert-true "hop 1 over weight 4: 10 * 0.8 = 8" (close? (score-of 2 hits) 8.0))
    (assert-true "hop 1 over weight 1: 10 * 0.5 = 5" (close? (score-of 5 hits) 5.0))
    (assert-true "hop 2 walks an edge backwards: 8 * 2/3"
                 (close? (score-of 3 hits) (/ 16.0 3.0)))
    (assert-equal "two hops stop before node 4" (score-of 4 hits) #f)
    (assert-equal "an unconnected node is not reached" (score-of 6 hits) #f)
    (assert-equal "best first" (ids hits) '(1 2 3 5)))
  (assert-true "three hops reach node 4: 16/3 * 2/3"
               (close? (score-of 4 (graph-store-spread g (list (cons 1 10.0)) 3))
                       (/ 32.0 9.0)))
  (assert-equal "zero hops returns the seeds"
                (graph-store-spread g (list (cons 1 10.0)) 0) (list (cons 1 10.0)))
  (assert-equal "no seeds, no hits" (graph-store-spread g '() 2) '())
  (graph-store-add-edge! g 1 6 "follows" 0.5 t0)
  (assert-true "a follows edge carries by its weight too: 10 * 1/3"
               (close? (score-of 6 (graph-store-spread g (list (cons 1 10.0)) 1)) (/ 10.0 3.0)))
  (sqlite-run (graph-store-db g) "DELETE FROM edge WHERE kind = 'follows'" '())

  (display "\nTest 10: a node reached twice keeps its best score, not the sum\n")
  (graph-store-add-edge! g 5 2 "related" 0.5 t0)
  (let ((hits (graph-store-spread g (list (cons 1 10.0) (cons 5 1.0)) 1)))
    (assert-true "node 2 keeps 8 from seed 1 over 1/3 from seed 5"
                 (close? (score-of 2 hits) 8.0))
    (assert-true "seed 5 rises to the 5 that seed 1 gives it"
                 (close? (score-of 5 hits) 5.0))
    (assert-true "seed 1 keeps 10 over the 0.5 from seed 5"
                 (close? (score-of 1 hits) 10.0)))
  (let ((hits (graph-store-spread g (list (cons 2 1.0) (cons 3 1.0)) 0)))
    (assert-equal "tied scores list the smaller id first" (ids hits) '(2 3))))
(remove-db path)

(display "\nTest 10b: spread keeps its hop limit whatever the seed order\n")
;; A=1 - X=2 - Z=3, unit edges, one hop. Z is two hops from A, so only
;; seed X may reach it: 1 * 1/2 = 0.5.
(let ((g (make-graph-store path)))
  (for-each (lambda (i) (graph-store-add-node! g "note" (format "n~a" i) t0)) '(1 2 3))
  (sqlite-run (graph-store-db g) "DELETE FROM edge" '())
  (graph-store-add-edge! g 1 2 "related" 1.0 t0)
  (graph-store-add-edge! g 2 3 "related" 1.0 t0)
  (let ((ax (graph-store-spread g (list (cons 1 10.0) (cons 2 1.0)) 1))
        (xa (graph-store-spread g (list (cons 2 1.0) (cons 1 10.0)) 1)))
    (assert-true "A first: Z gets 0.5, not 2.5 through a raised X" (close? (score-of 3 ax) 0.5))
    (assert-true "X first: Z gets 0.5" (close? (score-of 3 xa) 0.5))
    (assert-equal "both orders agree" ax xa)))
(remove-db path)

(display "\nTest 10d: the fanout is spent on new neighbours, not the node arrived from\n")
;; seed P=1 -> C=2 at weight 10; C also joins leaves 3..7 at weights 1..5.
;; The P-C edge is C's strongest, but P already outscores anything C can
;; offer it, so all five leaves are reached.
(let ((g (make-graph-store path)))
  (for-each (lambda (i) (graph-store-add-node! g "note" (format "n~a" i) t0)) '(1 2 3 4 5 6 7))
  (sqlite-run (graph-store-db g) "DELETE FROM edge" '())
  (graph-store-add-edge! g 1 2 "related" 10.0 t0)
  (for-each (lambda (leaf) (graph-store-add-edge! g 2 leaf "related" (inexact (- leaf 2)) t0))
            '(3 4 5 6 7))
  (let ((hits (graph-store-spread g (list (cons 1 10.0)) 2)))
    (assert-true "the weakest leaf is reached" (score-of 3 hits))
    (assert-equal "seed, middle and five leaves" (length hits) 7)))
(remove-db path)

(display "\nTest 10e: a neighbour tied with the spreading node takes no fanout place\n")
;; Seeds A=1 and B=2 both score 1.0 and share a weight 10 edge. A also
;; joins leaves 3..7 at weights 1..5. B ties A, so no offer can raise it,
;; and all five leaves are reached.
(let ((g (make-graph-store path)))
  (for-each (lambda (i) (graph-store-add-node! g "note" (format "n~a" i) t0)) '(1 2 3 4 5 6 7))
  (sqlite-run (graph-store-db g) "DELETE FROM edge" '())
  (graph-store-add-edge! g 1 2 "related" 10.0 t0)
  (for-each (lambda (leaf) (graph-store-add-edge! g 1 leaf "related" (inexact (- leaf 2)) t0))
            '(3 4 5 6 7))
  (let ((hits (graph-store-spread g (list (cons 1 1.0) (cons 2 1.0)) 1)))
    (assert-true "the weakest leaf of A is reached" (score-of 3 hits))))
(remove-db path)

(display "\nTest 10f: what spread reaches does not depend on node ids\n")
;; Seed S=1 reaches A over weight 1 and B over weight 100. B joins N at
;; weight 100; A joins N at weight 50 and leaves L1..L5 at weights 1..5.
;; Two hops. Built twice with the ids of A and B swapped. With a skip
;; read from the live table, whichever of A and B ran first decided
;; whether N took one of A's fanout places.
(define (swap-graph a b)
  ;; ids: S=1, a, b, N=4, leaves 5..9
  (let ((g (make-graph-store path)))
    (for-each (lambda (i) (graph-store-add-node! g "note" (format "n~a" i) t0)) '(1 2 3 4 5 6 7 8 9))
    (sqlite-run (graph-store-db g) "DELETE FROM edge" '())
    (graph-store-add-edge! g 1 a "related" 1.0 t0)
    (graph-store-add-edge! g 1 b "related" 100.0 t0)
    (graph-store-add-edge! g b 4 "related" 100.0 t0)
    (graph-store-add-edge! g a 4 "related" 50.0 t0)
    (for-each (lambda (leaf) (graph-store-add-edge! g a leaf "related" (inexact (- leaf 4)) t0))
              '(5 6 7 8 9))
    (let ((hits (graph-store-spread g (list (cons 1 10.0)) 2)))
      (sqlite-close (graph-store-db g))
      (remove-db path)
      hits)))
(let ((a-first (swap-graph 2 3))
      (b-first (swap-graph 3 2)))
  (assert-equal "same number of nodes either way" (length a-first) (length b-first))
  (assert-equal "the weakest leaf is missed either way"
                (list (score-of 5 a-first) (score-of 5 b-first)) '(#f #f)))

(display "\nTest 10g: a weight must be finite\n")
(let ((g (make-graph-store path)))
  (graph-store-add-node! g "note" "a" t0)
  (graph-store-add-node! g "note" "b" t0)
  (assert-raises "an infinite weight is refused"
                 (lambda () (graph-store-add-edge! g 2 1 "recalled" +inf.0 t0)))
  (assert-raises "a NaN weight is refused"
                 (lambda () (graph-store-add-edge! g 2 1 "recalled" +nan.0 t0))))
(remove-db path)

(display "\nTest 10h: an equal offer does not spread a node again\n")
;; Seeds S1=1 (8) and S2=2 (16). Hop 1: X=3 gets 4 from S1, Y=4 gets 8
;; from S2. Hop 2: X fills its fanout with P1..P5=5..9 (weight 10), so
;; Z=10 (weight 1) is left out; Y offers X exactly 4 again and lifts
;; P1..P4 to 4. Spreading X a second time in hop 3 would skip P1..P4,
;; which now tie it, and hand Z the free place.
(let ((g (make-graph-store path)))
  (for-each (lambda (i) (graph-store-add-node! g "note" (format "n~a" i) t0))
            '(1 2 3 4 5 6 7 8 9 10))
  (sqlite-run (graph-store-db g) "DELETE FROM edge" '())
  (graph-store-add-edge! g 1 3 "related" 1.0 t0)
  (graph-store-add-edge! g 2 4 "related" 1.0 t0)
  (graph-store-add-edge! g 4 3 "related" 1.0 t0)
  (for-each (lambda (p) (graph-store-add-edge! g 4 p "related" 1.0 t0)) '(5 6 7 8))
  (for-each (lambda (p) (graph-store-add-edge! g 3 p "related" 10.0 t0)) '(5 6 7 8 9))
  (graph-store-add-edge! g 3 10 "related" 1.0 t0)
  (let ((hits (graph-store-spread g (list (cons 1 8.0) (cons 2 16.0)) 3)))
    (assert-true "X holds 4" (close? (score-of 3 hits) 4.0))
    (assert-true "P1 holds Y's 4" (close? (score-of 5 hits) 4.0))
    (assert-equal "Z stays outside X's fanout" (score-of 10 hits) #f)))
(remove-db path)

(display "\nTest 11: spread walks only the strongest edges of each node\n")
(let* ((g (make-graph-store path))
       (count (+ graph-spread-fanout 2)))
  (graph-store-add-node! g "input" "hub" t0)
  (let loop ((i 1))
    (when (<= i count)
      (graph-store-add-node! g "note" (format "leaf ~a" i) t0)
      (loop (+ i 1))))
  (sqlite-run (graph-store-db g) "DELETE FROM edge" '())
  ;; leaf i hangs off the hub with weight i, so the weakest are leaves 1 and 2
  (let loop ((i 1))
    (when (<= i count)
      (graph-store-add-edge! g 1 (+ i 1) "related" (inexact i) t0)
      (loop (+ i 1))))
  (let ((reached (ids (graph-store-spread g (list (cons 1 1.0)) 1))))
    (assert-equal "fanout is 5" graph-spread-fanout 5)
    (assert-equal "hub plus the five strongest leaves" (length reached) (+ graph-spread-fanout 1))
    (assert-equal "the weakest leaf is not reached" (memv 2 reached) #f)
    (assert-equal "the second weakest is not reached" (memv 3 reached) #f)
    (assert-true "the strongest is reached" (memv (+ count 1) reached))))
(remove-db path)

;; Hub 1 joins nodes 2 to 5 at weight 100, which leaves one fanout place for
;; 6 and 7. edges, lists (dst kind weight at), join the hub to those two.
;; Returns which of them a spread reaches.
(define (last-place . edges)
  (let ((g (make-graph-store path)))
    (for-each (lambda (i) (graph-store-add-node! g "note" (format "n~a" i) t0)) '(1 2 3 4 5 6 7))
    (sqlite-run (graph-store-db g) "DELETE FROM edge" '())
    (for-each (lambda (n) (graph-store-add-edge! g 1 n "related" 100.0 t0)) '(2 3 4 5))
    (for-each (lambda (e) (apply graph-store-add-edge! g 1 e)) edges)
    (let ((reached (ids (graph-store-spread g (list (cons 1 1.0)) 1))))
      (sqlite-close (graph-store-db g))
      (remove-db path)
      (filter (lambda (n) (memv n reached)) '(6 7)))))

(display "\nTest 11b: among similar weights the newer edge wins\n")
(let ((t1 (+ t0 day)))
  (assert-equal "equal weights: the newer edge"
                (last-place (list 6 "related" 1.0 t0) (list 7 "related" 1.0 t1)) '(7))
  (assert-equal "whichever node is older"
                (last-place (list 6 "related" 1.0 t1) (list 7 "related" 1.0 t0)) '(6))
  (assert-equal "a little weaker but newer"
                (last-place (list 6 "related" 1.0 t0) (list 7 "related" 0.96 t1)) '(7))
  (assert-equal "and a little weaker on the other node"
                (last-place (list 6 "related" 0.96 t1) (list 7 "related" 1.0 t0)) '(6))
  (assert-equal "over 10% weaker loses, however new"
                (last-place (list 6 "related" 1.0 t0) (list 7 "related" 0.9 t1)) '(6))
  (assert-equal "nor is 18% similar"
                (last-place (list 6 "related" 1.09 t0) (list 7 "related" 0.92 t1)) '(6))
  (assert-equal "for the other node too"
                (last-place (list 6 "related" 0.9 t1) (list 7 "related" 1.0 t0)) '(7))
  (assert-equal "similar and of one time: the smaller id"
                (last-place (list 6 "related" 0.96 t0) (list 7 "related" 1.0 t0)) '(6))
  (assert-equal "a follows edge over a long gap loses to an older edge of weight 1"
                (last-place (list 6 "follows" 0.18 t1) (list 7 "related" 1.0 t0)) '(7))
  ;; Node 6 has two edges. The heavier one is the older.
  (assert-equal "two edges to one neighbour count at the heavier one's time"
                (last-place (list 6 "related" 1.0 t0) (list 6 "recalled" 0.96 (+ t1 day))
                            (list 7 "related" 1.0 t1))
                '(7))
  (assert-equal "or the newer time when they weigh the same"
                (last-place (list 6 "related" 1.0 (+ t1 day)) (list 6 "recalled" 1.0 t0)
                            (list 7 "related" 1.0 t1))
                '(6))
  (assert-equal "in either order"
                (last-place (list 6 "related" 1.0 t0) (list 6 "recalled" 1.0 (+ t1 day))
                            (list 7 "related" 1.0 t1))
                '(6))
  ;; Node 6 joined the hub first. Its edge is then strengthened, too little to
  ;; weigh more than a similar amount.
  (assert-equal "an edge strengthened since counts as newer than one written since"
                (last-place (list 6 "recalled" 1.0 t0) (list 7 "recalled" 1.0 t1)
                            (list 6 "recalled" 0.01 (+ t1 day)))
                '(6)))

(display "\nTest 11c: of nodes with one score, the newer connection comes first\n")
;; Seed 1 joins 2, 3 and 4 at weight 1, newest edge to 3. Seed 5 scores what
;; they get.
(let ((g (make-graph-store path)))
  (for-each (lambda (i) (graph-store-add-node! g "note" (format "n~a" i) t0)) '(1 2 3 4 5 6))
  (sqlite-run (graph-store-db g) "DELETE FROM edge" '())
  (graph-store-add-edge! g 1 2 "related" 1.0 t0)
  (graph-store-add-edge! g 1 3 "related" 1.0 (+ t0 day))
  (graph-store-add-edge! g 1 4 "related" 1.0 t0)
  (assert-equal "seeds, then by the edge's time, then by id"
                (graph-store-spread g '((1 . 10.0) (5 . 5.0)) 1)
                '((1 . 10.0) (5 . 5.0) (3 . 5.0) (2 . 5.0) (4 . 5.0)))
  ;; Seed 6 gives 4 the same score over a newer edge, and 3 over an older.
  (graph-store-add-edge! g 6 4 "related" 1.0 (+ t0 (* 2 day)))
  (graph-store-add-edge! g 6 3 "related" 1.0 (- t0 day))
  (for-each (lambda (seeds)
              (assert-equal "two edges that give one score count at the newer"
                            (ids (graph-store-spread g seeds 1)) '(1 6 4 3 2)))
            '(((1 . 10.0) (6 . 10.0)) ((6 . 10.0) (1 . 10.0))))
  ;; Seed 5 is worth less than what 1 gives it, over the oldest edge here.
  (graph-store-add-edge! g 1 5 "related" 1.0 (- t0 (* 2 day)))
  (assert-equal "a raised seed counts at the edge that raised it"
                (graph-store-spread g '((1 . 10.0) (5 . 1.0)) 1)
                '((1 . 10.0) (3 . 5.0) (2 . 5.0) (4 . 5.0) (5 . 5.0))))
(remove-db path)

(display "\nTest 12: the store reopens, and the schema is created by table\n")
(let ((g (make-graph-store path)))
  (graph-store-add-node! g "input" "kept across opens")
  (sqlite-close (graph-store-db g)))
(let ((g (make-graph-store path)))
  (assert-equal "a reopened store keeps its nodes" (graph-store-count g) 1)
  (assert-equal "and its search index" (length (graph-store-search g "kept" 5)) 1)
  (assert-equal "and the next node follows the old one"
                (and (graph-store-edge-weight g (graph-store-add-node! g "reply" "ok" t0) 1 "follows") #t)
                #t)
  (assert-equal "schema version 8"
                (vector-ref (car (sqlite-query (graph-store-db g) "PRAGMA user_version" '())) 0)
                8)
  (sqlite-close (graph-store-db g)))
(remove-db path)
(let ((db (sqlite-open path)))
  (sqlite-exec db "PRAGMA user_version = 9")
  (sqlite-close db))
(let ((g (make-graph-store path)))
  (assert-equal "a file with a foreign user_version still gets the tables"
                (graph-store-add-node! g "input" "x") 1))
(remove-db path)

;; The kind and summarised members of every summary, by id, written or not.
(define (all-summaries g)
  (map (lambda (r) (cons (vector-ref r 0) (graph-store-members g (vector-ref r 0))))
       (sqlite-query (graph-store-db g)
         "SELECT node_id FROM node WHERE kind = 'summary' ORDER BY node_id" '())))

(define (add-inputs! g n)
  (do ((i 0 (+ i 1))) ((= i n))
    (graph-store-add-node! g "input" (format "fact ~a" i) t0)))

(display "\nTest 13: groups get summary nodes, and only changed groups are listed again\n")
(let ((g (make-graph-store path)))
  (add-inputs! g 9)
  (assert-equal "nine nodes since the last split" (graph-store-unsplit-count g) 9)
  (assert-equal "no summaries yet" (graph-store-summaries g) '())
  (graph-store-set-groups! g '((3 1 2) (4 5 6)))
  (assert-equal "each group has a summary with its members in order"
                (all-summaries g) '((10 1 2 3) (11 4 5 6)))
  (assert-equal "both wait to be written" (graph-store-unwritten g) '(10 11))
  (assert-equal "a summary is not a node waiting for a description" (graph-store-pending g) '())
  (assert-equal "an unwritten summary is not listed" (graph-store-summaries g) '())
  (assert-equal "nothing new since the split" (graph-store-unsplit-count g) 0)
  (graph-store-set-description! g 10 "tulips")
  (graph-store-set-description! g 11 "roses")
  (assert-equal "written summaries are listed" (graph-store-summaries g) '(10 11))
  (assert-equal "none waits" (graph-store-unwritten g) '())
  (assert-equal "a summary is searchable" (map car (graph-store-search g "tulips" 5)) '(10))
  (assert-equal "but not among the steps" (graph-store-search g "tulips" 5 'step) '())
  (assert-equal "steps are found among the steps"
                (length (graph-store-search g "fact" 20 'step)) 9)
  (graph-store-set-groups! g '((4 5 6) (2 1 3)))
  (assert-equal "the same groups change nothing" (graph-store-unwritten g) '())
  (assert-equal "and keep their nodes" (all-summaries g) '((10 1 2 3) (11 4 5 6)))
  (graph-store-set-groups! g '((1 7 8) (4 5 6 9) (2 3)))
  (assert-equal "a group keeps the summary it shares most members with"
                (all-summaries g) '((10 2 3) (11 4 5 6 9) (12 1 7 8)))
  (assert-equal "every changed group waits" (graph-store-unwritten g) '(10 11 12))
  (assert-equal "a changed summary keeps its old text until then"
                (graph-node-description (graph-store-get g 11)) "roses")
  (assert-equal "and stays listed" (graph-store-summaries g) '(10 11))
  (graph-store-set-groups! g '((4 5 6 9)))
  (assert-equal "a group that is gone loses its summary" (all-summaries g) '((11 4 5 6 9)))
  (assert-equal "and its place in the search" (graph-store-search g "tulips" 5) '())
  (assert-equal "no step was lost" (length (graph-store-newest g 100)) 9)
  (assert-raises "a group naming a missing node is refused"
                 (lambda () (graph-store-set-groups! g '((1 2 999)))))
  (assert-equal "and changes nothing" (all-summaries g) '((11 4 5 6 9))))
(remove-db path)

(let ((g (make-graph-store path)))
  (add-inputs! g 6)
  (graph-store-set-groups! g '())
  (assert-equal "a split that finds no group still counts" (graph-store-unsplit-count g) 0)
  (graph-store-set-groups! g '((1 2)))                        ; summary 7
  (graph-store-set-groups! g '((1 3) (2 4)))
  (assert-equal "one shared member is enough, and a tie goes to the earlier group"
                (all-summaries g) '((7 1 3) (8 2 4)))
  (graph-store-set-groups! g '((5 6)))
  (assert-equal "a group that shares no member with a summary does not take it over"
                (all-summaries g) '((9 5 6))))
(remove-db path)

(display "\nTest 13b: a summary pass keeps its own count of steps and its own list\n")
(let ((g (make-graph-store path)))
  (add-inputs! g 9)
  (graph-store-set-groups! g '((1 2 3) (4 5 6)))              ; summaries 10 and 11
  (assert-equal "a split does not touch the count" (graph-store-steps-since-pass g) 9)
  (assert-equal "nor the list" (graph-store-pass-waiting g) '())
  (graph-store-begin-pass! g)
  (assert-equal "a pass that begins resets the count" (graph-store-steps-since-pass g) 0)
  (assert-equal "and lists the summaries that wait" (graph-store-pass-waiting g) '(10 11))
  (assert-equal "a step after it is new" (begin (graph-store-add-node! g "input" "next" t0)
                                                (graph-store-steps-since-pass g)) 1)
  (graph-store-set-description! g 10 "tulips")
  (graph-store-set-groups! g '((1 2) (4 5) (7 8 9)))
  (assert-equal "all three wait" (graph-store-unwritten g) '(10 11 13))
  (assert-equal "but one the pass wrote is not its work again, nor is a later one"
                (graph-store-pass-waiting g) '(11))
  (sqlite-close (graph-store-db g)))
(let ((g (make-graph-store path)))
  (assert-equal "another process goes on with the list" (graph-store-pass-waiting g) '(11))
  (assert-equal "and the count" (graph-store-steps-since-pass g) 1)
  (graph-store-set-groups! g '((7 8 9)))
  (assert-equal "a summary that is deleted leaves the list" (graph-store-pass-waiting g) '())
  (graph-store-begin-pass! g)
  (assert-equal "the next pass takes what waits then" (graph-store-pass-waiting g) '(13))
  (graph-store-set-groups! g '((1 2 3) (7 8 9)))
  (graph-store-begin-pass! g)
  (assert-equal "with what the pass before left" (graph-store-pass-waiting g) '(13 14))
  (sqlite-close (graph-store-db g)))
(remove-db path)

(display "\nTest 13c: one group gets a summary of the steps it holds now\n")
(let ((g (make-graph-store ":memory:")))
  (add-inputs! g 6)
  (graph-store-set-groups! g '((1 2 3)) '((4 5 6)))           ; summary 7
  (graph-store-set-description! g 7 "tulips")
  (assert-equal "a summary written for just these steps stays" (graph-store-cover-group! g 7 3) #f)
  (assert-equal "and does not wait" (graph-store-unwritten g) '())
  (let ((new (graph-store-add-node! g "input" "next" t0)))
    (graph-store-add-edge! g new 1 "related" 1.0 t0)
    (assert-equal "a step is placed in its group" (graph-store-place! g new) 7)
    (assert-equal "which the summary does not cover yet" (graph-store-members g 7) '(1 2 3))
    (assert-equal "then it does" (begin (graph-store-cover-group! g 7 3) (graph-store-members g 7)) (list 1 2 3 new)))
  (assert-equal "and waits, with its old text" (list (graph-store-unwritten g) (graph-store-summaries g)) '((7) (7)))
  (assert-equal "one that waits is returned, changed or not" (graph-store-cover-group! g 7 3) 7)
  (assert-equal "a group that is too small gets none" (graph-store-cover-group! g 4 4) #f)
  (assert-equal "and keeps its name" (graph-store-group g 5) 4)
  (let ((id (graph-store-cover-group! g 4 3)))
    (assert-equal "one named by a step gets a summary" (graph-store-members g id) '(4 5 6))
    (assert-equal "that waits" (graph-store-unwritten g) (list 7 id))
    (assert-equal "and names the group" (map (lambda (s) (graph-store-group g s)) '(4 5 6)) (list id id id))
    (assert-equal "and no other" (graph-store-group g 1) 7)))

(display "\nTest 14: a summary takes no part in recency or spreading\n")
(let ((g (make-graph-store path)))
  (add-inputs! g 3)
  (graph-store-set-groups! g '((1 2 3)))
  (graph-store-set-description! g 4 "facts")
  (assert-equal "newest leaves it out" (graph-store-newest g 10) '(3 2 1))
  (assert-equal "the next node gets a new id" (graph-store-add-node! g "input" "next" t0) 5)
  (assert-equal "and follows the last step" (graph-store-edge-weight g 5 3 "follows") 1.0)
  (assert-equal "not the summary" (graph-store-edge-weight g 5 4 "follows") #f)
  (assert-equal "one node since the split" (graph-store-unsplit-count g) 1)
  (assert-equal "a step's spread does not enter its summary"
                (assv 4 (graph-store-spread g '((1 . 1.0)) 2)) #f)
  (assert-equal "nor a summary's its steps" (graph-store-spread g '((4 . 1.0)) 2) '((4 . 1.0)))
  (assert-raises "only set-groups! writes a summary"
                 (lambda () (graph-store-add-node! g "summary" "x")))
  (assert-raises "or its edges"
                 (lambda () (graph-store-add-edge! g 4 5 "summarises" 1.0))))
(remove-db path)

(display "\nTest 14b: a revision takes back the summaries written from what it hides\n")
(let ((g (make-graph-store path)))
  (add-inputs! g 9)                                           ; 2 is the call that wrote note 4
  (sqlite-exec (graph-store-db g) "UPDATE node SET kind = 'tool_call' WHERE node_id = 2")
  (graph-store-add-edge! g 4 2 "result_of" 1.0 t0)
  (graph-store-set-groups! g '((1 2 3) (4 5 6) (7 8)))        ; summaries 10, 11, 12
  (for-each (lambda (id text) (graph-store-set-description! g id text)) '(10 11 12) '("lisbon" "porto" "faro"))
  (graph-store-add-edge! g 9 7 "related" 1.0 t0)
  (assert-equal "another edge takes back nothing" (graph-store-summaries g) '(10 11 12))
  (graph-store-add-edge! g 9 4 "revises" 1.0 t0)
  (assert-equal "the summaries over the note and over its call are gone from the index"
                (graph-store-summaries g) '(12))
  (assert-equal "and wait to be written again" (graph-store-unwritten g) '(10 11))
  (assert-equal "and are not found by their old words" (graph-store-search g "lisbon porto" 5) '())
  (assert-equal "their members stay" (all-summaries g) '((10 1 2 3) (11 4 5 6) (12 7 8)))
  (for-each (lambda (id text) (graph-store-set-description! g id text)) '(10 11) '("lisbon" "porto"))
  (graph-store-set-groups! g '((1 2 3) (4 5) (6 7 8)))        ; 6 left 11, whose text may still tell of it
  (graph-store-add-edge! g 9 6 "revises" 1.0 t0)
  (assert-equal "so does a summary that waits, since the note may just have left its group"
                (graph-store-summaries g) '(10)))
(remove-db path)

(display "\nTest 15: a graph file from before summaries is upgraded in place\n")
(define fixture
  (string-append (path-parent (car (command-line))) "/fixtures/graph-v1.db"))
(define (copy-file from to)
  (let ((in (open-file-input-port from))
        (out (open-file-output-port to (file-options no-fail))))
    (put-bytevector out (get-bytevector-all in))
    (close-port in)
    (close-port out)))
(copy-file fixture path)
(let ((g (make-graph-store path)))
  (assert-equal "its nodes are kept" (graph-store-newest g 10) '(3 2 1))
  (assert-equal "with their kind, text and time"
                (let ((n (graph-store-get g 1)))
                  (list (graph-node-kind n) (graph-node-body n) (graph-node-at n)))
                '("input" "the tulips need water" 1000))
  (assert-equal "and the wait for a description" (graph-store-pending g) '(3))
  (assert-equal "and edges" (graph-store-edge-weight g 2 1 "result_of") 2.5)
  (assert-equal "search still works" (map car (graph-store-search g "tulips" 5)) '(1))
  (graph-store-set-description! g 1 "roses")
  (assert-equal "and follows a new description" (map car (graph-store-search g "roses" 5)) '(1))
  (assert-equal "forgetting the old one" (graph-store-search g "tulips" 5) '())
  (assert-equal "every node counts as new" (graph-store-unsplit-count g) 3)
  (assert-equal "ids go on" (graph-store-add-node! g "note" "n") 4)
  (graph-store-set-groups! g '((1 2 3)))
  (assert-equal "it takes summaries" (all-summaries g) '((5 1 2 3)))
  (assert-raises "edges still need their nodes"
                 (lambda () (graph-store-add-edge! g 1 999 "related" 1.0)))
  (assert-equal "no step names a tool" (map (lambda (id) (graph-node-source (graph-store-get g id))) '(1 2 3))
                '(#f #f #f))
  (assert-equal "schema version 8"
                (vector-ref (car (sqlite-query (graph-store-db g) "PRAGMA user_version" '())) 0) 8)
  (sqlite-close (graph-store-db g)))
(let ((g (make-graph-store path)))
  (assert-equal "reopening keeps the summaries" (all-summaries g) '((5 1 2 3)))
  (assert-equal "and the split's place" (graph-store-unsplit-count g) 0))
(remove-db path)

;; ---------------------------------------------------------------------------
(display "\nTest 16: a step keeps the name of the tool that made it, and its label shows it\n")
(let* ((g (make-graph-store ":memory:"))
       (label (lambda (id) (graph-node-label (graph-store-get g id))))
       (source (lambda (id) (graph-node-source (graph-store-get g id)))))
  (graph-store-add-node! g "tool_result" "a page" t0 "fetch")
  (graph-store-add-node! g "tool_result" "a page")
  (graph-store-add-node! g "tool_result" "yes, do it" #f "ask_user")
  (graph-store-add-node! g "input" "the port?")
  (graph-store-add-node! g "tool_call" "ask_user {}" #f "ask_user")
  (graph-store-add-node! g "tool_result" "x" #f "bad]\n[9 user name")
  (graph-store-add-node! g "tool_result" "x" #f "azAZ09_-")
  (assert-equal "the source is kept" (map source '(1 3 5)) '("fetch" "ask_user" "ask_user"))
  (assert-equal "and is #f when none was given" (map source '(2 4)) '(#f #f))
  (assert-equal "a time given beside it is kept" (graph-node-at (graph-store-get g 1)) t0)
  (assert-true "a time of #f means now"
               (<= (abs (- (graph-node-at (graph-store-get g 3)) (time-second (current-time)))) 5))
  (assert-equal "a result's label names its tool" (label 1) "result fetch")
  (assert-equal "a result of no known tool is a plain result" (label 2) "result")
  (assert-equal "what the ask_user tool returned is the user's" (label 3) "user")
  (assert-equal "and so is an input" (label 4) "user")
  (assert-equal "a call to ask_user is not" (label 5) "tool_call")
  (assert-equal "a tool's name cannot forge an entry" (label 6) "result bad___9_user_name")
  (assert-equal "an ordinary name is shown as it is" (label 7) "result azAZ09_-")
  (sqlite-close (graph-store-db g)))

;; ---------------------------------------------------------------------------
(display "\nTest 17: a graph file from before sources is upgraded in place\n")
(copy-file (string-append (path-parent (car (command-line))) "/fixtures/graph-v2.db") path)
(let ((g (make-graph-store path)))
  (assert-equal "its steps are kept" (graph-store-newest g 10) '(4 3 2 1))
  (assert-equal "and name no tool"
                (map (lambda (id) (graph-node-source (graph-store-get g id))) '(1 2 3 4 5)) '(#f #f #f #f #f))
  (assert-equal "an old input is the user's" (graph-node-label (graph-store-get g 1)) "user")
  (assert-equal "an old result is a plain result" (graph-node-label (graph-store-get g 3)) "result")
  (assert-equal "the summary is kept" (all-summaries g) '((5 1 2 3 4)))
  (assert-equal "with its text" (graph-node-description (graph-store-get g 5)) "the staging port")
  (assert-equal "and the split's place" (graph-store-unsplit-count g) 0)
  (assert-equal "where its last summary pass began too" (graph-store-steps-since-pass g) 0)
  (assert-equal "which left nothing" (graph-store-pass-waiting g) '())
  (assert-equal "and edges" (graph-store-edge-weight g 3 2 "result_of") 2.5)
  (assert-equal "and the wait for a description" (graph-store-pending g) '(3))
  (assert-equal "schema version 8"
                (vector-ref (car (sqlite-query (graph-store-db g) "PRAGMA user_version" '())) 0) 8)
  (assert-equal "a new step takes a source"
                (graph-node-source (graph-store-get g (graph-store-add-node! g "tool_result" "r" t0 "fetch")))
                "fetch")
  (sqlite-close (graph-store-db g)))
(let ((g (make-graph-store path)))
  (assert-equal "reopening keeps the source" (graph-node-source (graph-store-get g 6)) "fetch")
  (assert-equal "and does not move the pass" (graph-store-steps-since-pass g) 1)
  ;; As a build before passes left it: one summary still waits.
  (sqlite-exec (graph-store-db g) "DROP TABLE pass; DROP TABLE pass_summary; UPDATE node SET pending = 1 WHERE node_id = 5")
  (sqlite-close (graph-store-db g)))
(let ((g (make-graph-store path)))
  (assert-equal "an upgraded file goes on writing the summaries that wait" (graph-store-pass-waiting g) '(5))
  (sqlite-close (graph-store-db g)))
(remove-db path)

;; ---------------------------------------------------------------------------
(display "\nTest 18: every step is in a group, and place! moves it to the one its edges choose\n")
(define (groups-of g ids) (map (lambda (id) (graph-store-group g id)) ids))
(let* ((g (make-graph-store ":memory:"))
       (add! (lambda () (graph-store-add-node! g "note" "n" t0)))
       (join! (lambda (a b w) (graph-store-add-edge! g a b "related" w t0))))
  (assert-equal "an empty graph has no current group" (graph-store-current-group g) #f)
  (let* ((a (add!)) (b (add!)))
    (assert-equal "a new step is a group of its own" (groups-of g (list a b)) (list a b))
    (assert-equal "with no edge that counts it stays so" (graph-store-place! g b) #f)
    (graph-store-add-edge! g b a "recalled" 5.0 t0)
    (assert-equal "follows and recalled do not count" (graph-store-place! g b) #f)
    (join! b a 1.0)
    (assert-equal "a tie moves it" (graph-store-place! g b) a)
    (assert-equal "and it is kept" (groups-of g (list a b)) (list a a))
    (assert-equal "the newest step's group is the current one" (graph-store-current-group g) a)
    (let* ((c (add!)) (d (add!)))
      (join! d c 1.0)
      (graph-store-place! g d)
      (assert-equal "a second group" (graph-store-current-group g) c)
      (let ((e (add!)))
        (join! e b 1.0)
        (join! a e 1.0)
        (join! e d 1.0)
        (assert-equal "edges count whichever way they point" (graph-store-place! g e) a))
      ;; a's group now has degree 7 and c's 3, and both ties weigh 1.
      (let ((f (add!)))
        (join! f a 1.0)
        (join! f c 1.0)
        (assert-equal "with equal ties the smaller group gains more" (graph-store-place! g f) c)
        (assert-equal "no other step moved" (groups-of g (list a b c d)) (list a a c c)))
      (assert-equal "a step stays with the one before it when told to"
                    (let ((h (add!))) (graph-store-stay! g h) (graph-store-group g h)) c)
      (assert-equal "no such step" (graph-store-group g 999) #f))))
(let* ((g (make-graph-store ":memory:"))
       (add! (lambda () (graph-store-add-node! g "note" "n" t0)))
       (join! (lambda (a b) (graph-store-add-edge! g a b "related" 1.0 t0)))
       (a (add!)) (b (add!)) (c (add!)) (d (add!)))
  (graph-store-stay! g a)
  (assert-equal "the first step has none before it" (graph-store-group g a) a)
  (join! b a)
  (graph-store-place! g b)
  (join! d c)
  (graph-store-place! g d)
  (let ((e (add!)))
    (join! e a)
    (join! e c)
    (assert-equal "an exact tie goes to the current group, not the smallest" (graph-store-place! g e) c)))

;; The step's ties are 1 to a group of degree 7 and 0.5 to one of 2.5, and
;; the graph's weight is 5.5: 11 - 1.5 * 7 is less than 5.5 - 1.5 * 2.5.
(let ((g (make-graph-store ":memory:")))
  (define (join! a b w) (graph-store-add-edge! g a b "related" w t0))
  (do ((i 0 (+ i 1))) ((= i 7)) (graph-store-add-node! g "note" "n" t0))
  (join! 2 1 1.0)
  (join! 3 2 1.0)
  (join! 4 3 1.0)
  (join! 6 5 1.0)
  (graph-store-set-groups! g '() '((1 2 3 4) (5 6)))
  (join! 7 1 1.0)
  (join! 7 5 0.5)
  (assert-equal "a weaker tie to a small group can gain more, by the graph's whole weight"
                (graph-store-place! g 7) 5))

(display "\nTest 18b: the group place! chooses is the one that makes modularity greatest\n")
;; The modularity of a split from its definition, exactly. edges are (a b w),
;; group maps a step to its group.
(define (modularity edges group)
  (let ((m (apply + (map caddr edges))) (degree (make-eqv-hashtable)))
    (define (add! c w) (hashtable-update! degree c (lambda (o) (+ o w)) 0))
    (for-each (lambda (e) (add! (group (car e)) (caddr e)) (add! (group (cadr e)) (caddr e))) edges)
    (- (/ (apply + (map caddr (filter (lambda (e) (= (group (car e)) (group (cadr e)))) edges))) m)
       (apply + (map (lambda (d) (expt (/ d (* 2 m)) 2)) (vector->list (hashtable-values degree)))))))
;; Repeatable random numbers.
(define seed 7)
(define (random-below n)
  (set! seed (mod (+ (* seed 1103515245) 12345) 2147483648))
  (mod (div seed 65536) n))
(let ((g (make-graph-store ":memory:")) (edges '()) (wrong 0) (moved 0))
  (define (join! a b kind w)
    (graph-store-add-edge! g a b kind w t0)
    (set! edges (cons (list a b (exact w)) edges)))
  (define (some-weight) (vector-ref '#(1.0 0.5 0.25 2.0) (random-below 4)))
  (do ((i 1 (+ i 1))) ((> i 300))
    (let ((id (graph-store-add-node! g "note" "n" t0)))
      (do ((k (if (= i 1) 0 (+ 1 (random-below 3))) (- k 1))) ((= k 0))
        (let ((other (+ 1 (random-below (- i 1)))) (w (some-weight)))
          (unless (exists (lambda (e) (and (= (car e) id) (= (cadr e) other))) edges)
            (join! id other "related" w)
            ;; Sometimes the same weight the other way as well.
            (when (= 0 (random-below 3)) (join! other id "triggered_by" w)))))
      (when (> i 1)
        (let* ((group (lambda (n) (graph-store-group g n)))
               (try (lambda (c) (modularity edges (lambda (n) (if (= n id) c (group n))))))
               (before (group (- id 1)))
               (near (map (lambda (e) (group (if (= (car e) id) (cadr e) (car e))))
                          (filter (lambda (e) (or (= (car e) id) (= (cadr e) id))) edges)))
               (most (apply max (map try near)))
               (best (filter (lambda (c) (= (try c) most)) near))
               (want (if (memv before best) before (apply min best))))
          (unless (= want before) (set! moved (+ moved 1)))
          (unless (eqv? want (graph-store-place! g id)) (set! wrong (+ wrong 1)))))
      (when (= i 60)
        (graph-store-set-groups! g '() (louvain-groups (graph-store-grouping-edges g))))))
  (assert-equal "never another group" wrong 0)
  (assert-true (format "though it often left the current one (~a of 299)" moved) (> moved 30)))

(display "\nTest 19: a full split writes every step's group again\n")
(let* ((g (make-graph-store ":memory:")))
  (do ((i 0 (+ i 1))) ((= i 8)) (graph-store-add-node! g "note" "n" t0))
  (graph-store-stay! g 8)
  (assert-equal "before the split" (graph-store-group g 8) 7)
  (graph-store-set-groups! g '((1 2 3)) '((6 5)))
  (let ((s (car (graph-store-unwritten g))))
    (assert-equal "a group with a summary is named by it, a smaller one by its first step, a lone step by itself"
                  (groups-of g '(1 2 3 4 5 6 7 8)) (list s s s 4 5 5 7 8))
    (assert-equal "a summary is in no group" (graph-store-group g s) #f)
    (assert-equal "the current group is the newest step's" (graph-store-current-group g) 8)
    (graph-store-set-groups! g '((1 2 3 4)))
    (assert-equal "it can be split again" (groups-of g '(1 4 5 6)) (list s s 5 6))))

(display "\nTest 20: a graph file from before step groups gets them\n")
(copy-file (string-append (path-parent (car (command-line))) "/fixtures/graph-v2.db") path)
(let ((g (make-graph-store path)))
  (assert-equal "from its summaries" (groups-of g '(1 2 3 4 5)) '(5 5 5 5 #f))
  (assert-equal "and a new step gets one too"
                (let ((id (graph-store-add-node! g "note" "n"))) (= id (graph-store-group g id))) #t)
  (graph-store-stay! g 6)
  (sqlite-close (graph-store-db g)))
(let ((g (make-graph-store path)))
  (assert-equal "reopening keeps them" (groups-of g '(1 6)) '(5 5))
  (sqlite-close (graph-store-db g)))
(copy-file fixture path)
(let ((g (make-graph-store path)))
  (assert-equal "without summaries each step is its own" (groups-of g '(1 2 3)) '(1 2 3))
  (sqlite-close (graph-store-db g)))
(remove-db path)

(display "\nTest 21: a file whose follows edges all weigh 1 gets their weights once\n")
(define (follows-weights g)
  (map (lambda (r) (two-places (vector-ref r 0)))
       (sqlite-query (graph-store-db g) "SELECT weight FROM edge WHERE kind = 'follows' ORDER BY src" '())))
(let ((g (make-graph-store path)))
  (graph-store-add-node! g "input" "a" t0)
  (graph-store-add-node! g "input" "b" (+ t0 day))
  (graph-store-add-node! g "input" "c" t0)                    ; dated a day before b
  (graph-store-set-groups! g '((1 2 3)))                      ; summary 4
  (graph-store-add-node! g "input" "d" (+ t0 3600))
  (graph-store-add-node! g "input" "e" (+ t0 3600))
  (graph-store-add-edge! g 2 1 "related" 1.0 t0)
  (assert-equal "as this build writes them" (follows-weights g) '(0.18 0.18 0.5 1.0))
  ;; As the build before left it.
  (sqlite-exec (graph-store-db g) "UPDATE edge SET weight = 1.0; PRAGMA user_version = 5")
  ;; It moved the time of an edge added twice, which says nothing of the gap.
  (sqlite-exec (graph-store-db g) "UPDATE edge SET at = at + 7200 WHERE src = 2 AND kind = 'follows'")
  (sqlite-close (graph-store-db g)))
(let ((g (make-graph-store path)))
  (assert-equal "opened, the same" (follows-weights g) '(0.18 0.18 0.5 1.0))
  (assert-equal "no other kind is touched" (graph-store-edge-weight g 2 1 "related") 1.0)
  (assert-equal "nor a summary's edges"
                (map vector->list
                     (sqlite-query (graph-store-db g)
                       "SELECT DISTINCT weight FROM edge WHERE kind = 'summarises'" '()))
                '((1.0)))
  (assert-equal "nor the time of an edge"
                (map (lambda (r) (- (vector-ref r 0) t0))
                     (sqlite-query (graph-store-db g) "SELECT at FROM edge WHERE kind = 'follows' ORDER BY src" '()))
                (list (+ day 7200) 0 3600 3600))
  (graph-store-add-edge! g 2 1 "follows" 1.0)
  (sqlite-close (graph-store-db g)))
(let ((g (make-graph-store path)))
  (assert-equal "opened again, nothing changes" (follows-weights g) '(1.18 0.18 0.5 1.0))
  (sqlite-close (graph-store-db g)))
(remove-db path)

(display "\nTest 22: a graph file from before procedures is upgraded in place\n")
(copy-file (string-append (path-parent (car (command-line))) "/fixtures/graph-v6.db") path)
(let ((g (make-graph-store path)))
  (assert-equal "its steps are kept" (graph-store-newest g 10) '(4 3 2 1))
  (assert-equal "with their source" (map (lambda (id) (graph-node-source (graph-store-get g id))) '(1 3)) '(#f "fetch"))
  (assert-equal "and their time" (graph-node-at (graph-store-get g 4)) 1000)
  (assert-equal "and the wait for a description" (graph-store-pending g) '(3))
  (assert-equal "and edges" (graph-store-edge-weight g 3 2 "result_of") 2.5)
  (assert-equal "and the summary" (all-summaries g) '((5 1 2 3 4)))
  (assert-equal "and the groups" (groups-of g '(1 2 3 4)) '(5 5 5 5))
  (assert-equal "search still works" (map car (graph-store-search g "water" 5)) '(4 1))
  (assert-equal "schema version 8"
                (vector-ref (car (sqlite-query (graph-store-db g) "PRAGMA user_version" '())) 0) 8)
  (assert-equal "the id of a deleted summary does not come back" (graph-store-add-node! g "note" "roses" t0) 7)
  (assert-equal "a new step is found" (map car (graph-store-search g "roses" 5)) '(7))
  (graph-store-set-description! g 7 "daisies")
  (assert-equal "by its new description" (map car (graph-store-search g "daisies" 5)) '(7))
  (assert-equal "and not its old one" (graph-store-search g "roses" 5) '())
  (assert-equal "it takes a procedure" (graph-store-add-procedure! g "f" "(define (f) 1)" "f" #t) 8)
  (assert-raises "edges still need their nodes"
                 (lambda () (graph-store-add-edge! g 1 999 "related" 1.0)))
  (sqlite-close (graph-store-db g)))
(let ((g (make-graph-store path)))
  (assert-equal "reopening keeps the procedure" (graph-store-procedures g) '(8))
  (sqlite-close (graph-store-db g)))
(remove-db path)

(display "\nTest 23: a procedure is stored once, and a new one of its name replaces it\n")
(let* ((g (make-graph-store ":memory:"))
       (body (lambda (id) (graph-node-body (graph-store-get g id))))
       (label (lambda (id) (graph-node-label (graph-store-get g id))))
       (take1 "(define (take-k k xs)\n  (if (= k 0) '() (cons (car xs) (take-k (- k 1) (cdr xs)))))")
       (take2 "(define (take-k k xs) (if (or (null? xs) (= k 0)) '() (cons (car xs) (take-k (- k 1) (cdr xs)))))")
       (a (graph-store-add-procedure! g "take-k" take1 "(take-k k xs)" #f t0)))
  (assert-equal "it is a node of its own kind" (graph-node-kind (graph-store-get g a)) "procedure")
  (assert-equal "holding the code" (body a) take1)
  (assert-equal "and the description" (graph-node-description (graph-store-get g a)) "(take-k k xs)")
  (assert-equal "and the time given" (graph-node-at (graph-store-get g a)) t0)
  (assert-equal "and nothing left to describe"
                (vector-ref (car (sqlite-query (graph-store-db g) "SELECT pending FROM node WHERE node_id = ?" (list a))) 0)
                0)
  (assert-equal "one that only ran says so" (label a) "procedure, ran, not proven correct")
  (assert-equal "the same code is not stored again, spaces and comments aside"
                (graph-store-add-procedure! g "take-k"
                  "(define (take-k k xs) ; first k\n (if (= k 0) '() (cons (car xs) (take-k (- k 1) (cdr xs)))))" "other" #t)
                a)
  (assert-equal "its text stays" (body a) take1)
  (assert-equal "a grader's word is added" (label a) "procedure, graded correct")
  (graph-store-add-procedure! g "take-k" take1 "x" #f)
  (assert-equal "and a run without one does not take it away" (label a) "procedure, graded correct")
  (let ((copy (graph-store-add-procedure! g "first-k" take1 "x" #t)))
    (assert-true "the same code under another name is another procedure" (not (eqv? copy a)))
    (let ((b (graph-store-add-procedure! g "take-k" take2 "(take-k k xs) safe" #t)))
      (assert-equal "new code of an old name takes its place" (graph-store-procedures g) (list copy b))
      (assert-raises "the file holds no two current ones of a name"
                     (lambda () (sqlite-run (graph-store-db g) "UPDATE procedure SET current = 1 WHERE node_id = ?" (list a))))
      (assert-equal "the old one is hidden as a revised note is" (graph-store-revised-ids g) (list a))
      (assert-equal "and kept" (body a) take1)
      (assert-equal "the old code again is the old node" (graph-store-add-procedure! g "take-k" take1 "x" #f) a)
      (assert-equal "which counts again" (graph-store-procedures g) (list a copy))
      (let ((note (graph-store-add-node! g "note" "take-k fails on a short list")))
        (graph-store-add-edge! g note a "revises" 1.0)
        (assert-equal "a note that corrects a procedure hides it" (graph-store-procedures g) (list copy))
        (assert-equal "its code is not taken back" (graph-store-add-procedure! g "take-k" take1 "x" #t) #f)
        (assert-equal "so it stays hidden" (graph-store-procedures g) (list copy))
        (graph-store-add-procedure! g "take-k" take2 "x" #t)
        (assert-equal "though other code of its name is" (graph-store-procedures g) (list copy b))
        (assert-equal "and is not displaced by it"
                      (begin (graph-store-add-procedure! g "take-k" take1 "x" #t) (graph-store-procedures g))
                      (list copy b)))))
  (assert-raises "a description over the limit is refused"
                 (lambda () (graph-store-add-procedure! g "f" "(define (f) 1)"
                              (make-string (+ graph-description-limit 1) #\a) #t)))
  (assert-raises "and so is a blank one"
                 (lambda () (graph-store-add-procedure! g "f" "(define (f) 1)" " " #t)))
  (sqlite-close (graph-store-db g)))

(display "\nTest 24: nothing but a search for procedures sees them\n")
(let* ((g (make-graph-store ":memory:"))
       (a (graph-store-add-node! g "input" "tulips" t0))
       (p (graph-store-add-procedure! g "water" "(define (water) 1)" "tulips tulips" #t t0))
       (b (graph-store-add-node! g "note" "tulips again" t0))
       (n (graph-store-add-node! g "note" "it is wrong" t0)))
  (assert-equal "the next step follows the last step" (graph-store-edge-weight g b a "follows") 1.0)
  (assert-equal "the procedure is joined to nothing"
                (sqlite-query (graph-store-db g) "SELECT * FROM edge WHERE src = ?1 OR dst = ?1" (list p)) '())
  (assert-equal "it is not among the newest steps" (graph-store-newest g 10) (list n b a))
  (assert-equal "it does not wait for a description" (graph-store-pending g) '())
  (assert-equal "it is in no group" (graph-store-group g p) #f)
  (assert-equal "it is no new step" (graph-store-unsplit-count g) 3)
  (assert-equal "nor one since the last pass" (graph-store-steps-since-pass g) 3)
  (graph-store-begin-pass! g)
  (assert-equal "the step a pass begins at is not since it" (graph-store-steps-since-pass g) 0)
  (assert-equal "a search finds only steps" (sort < (map car (graph-store-search g "tulips" 5))) (list a b))
  (assert-equal "so does one for steps" (sort < (map car (graph-store-search g "tulips" 5 'step))) (list a b))
  (assert-equal "one for procedures finds only them" (map car (graph-store-search g "tulips" 5 "procedure")) (list p))
  (graph-store-set-groups! g (list (list a b)))
  (assert-equal "a split puts it in no group" (graph-store-group g p) #f)
  (let ((before (map car (graph-store-spread g (list (cons n 1.0)) 2)))
        (edges (graph-store-grouping-edges g)))
    (graph-store-add-edge! g n p "revises" 1.0 t0)
    (assert-equal "a note that corrects it leads no spread to it"
                  (map car (graph-store-spread g (list (cons n 1.0)) 2)) before)
    (assert-equal "and is grouped no other way" (graph-store-grouping-edges g) edges)
    (assert-equal "nor placed" (graph-store-place! g n) #f))
  (sqlite-close (graph-store-db g)))

(display "\nTest 25: a search reads the text in a step's JSON, not its escapes\n")
(define (found g word) (sort < (map car (graph-store-search g word 9))))
(define printed "{\"result\":\"#<void>\",\"output\":\"hosts\\nstaging\\tbilling\\r\\u001bpayroll\\\\n\\\\\\nport\"}")
(define (json-steps! g)
  (graph-store-add-node! g "tool_result" printed t0 "execute_scheme_code")
  (graph-store-add-node! g "tool_result" "{\"status\":200,\"body\":\"hosts\\nstaging\"}" t0 "rest_api_call")
  (graph-store-add-node! g "tool_call" "write_file {\"text\":\"hosts\\nstaging\"}" t0 "write_file")
  (graph-store-add-node! g "tool_result" "a C file: \"hosts\\nstaging\"" t0 "read_file")
  (graph-store-add-node! g "tool_result" "Error: no file c:\\nstaging" t0 "rest_api_call"))
(define (check-json-steps g)
  (assert-equal "a word after a newline, in a result and in a call" (found g "staging") '(1 2 3))
  (assert-equal "text that is no JSON is left as it is" (found g "nstaging") '(4 5))
  (assert-equal "a word after a tab" (found g "billing") '(1))
  (assert-equal "after a control character" (found g "payroll") '(1))
  (assert-equal "after a backslash and a newline" (found g "port") '(1))
  (assert-equal "a backslash before an n is no newline" (found g "n") '(1)))
(let ((g (make-graph-store path)))
  (json-steps! g)
  (check-json-steps g)
  (graph-store-set-description! g 2 "C:\\new hosts")
  (assert-equal "a description the model wrote is left as it is" (list (found g "new") (found g "ew")) '((2) ()))
  (assert-equal "and its JSON is no longer found" (found g "staging") '(1 3))
  (let ((long (graph-store-add-node! g "tool_result"
                (string-append "{\"output\":\"hosts\\ntulips" (make-string 1000 #\space) "\"}") t0 "execute_scheme_code")))
    (assert-equal "the stand-in of a long one is read so too" (found g "tulips") (list long))
    (graph-store-set-description! g long "a garden")
    (assert-equal "until its description is written" (found g "tulips") '()))
  (sqlite-close (graph-store-db g)))
(remove-db path)

(display "\nTest 26: a graph file whose index held the escapes is indexed again, once\n")
(let ((g (make-graph-store path)))
  (json-steps! g)
  (graph-store-set-groups! g '((1 2 3)))
  (graph-store-set-description! g 6 "index of hosts")
  ;; As the build before left it.
  (sqlite-exec (graph-store-db g) "
    DROP TABLE node_fts; DROP TRIGGER node_ai; DROP TRIGGER node_au; DROP TRIGGER node_ad;
    CREATE VIRTUAL TABLE node_fts USING fts5(description, content='node', content_rowid='node_id');
    INSERT INTO node_fts(rowid, description) SELECT node_id, description FROM node;
    CREATE TRIGGER node_ai AFTER INSERT ON node BEGIN
      INSERT INTO node_fts(rowid, description) VALUES (new.node_id, new.description);
    END;
    CREATE TRIGGER node_au AFTER UPDATE OF description ON node BEGIN
      INSERT INTO node_fts(node_fts, rowid, description) VALUES ('delete', old.node_id, old.description);
      INSERT INTO node_fts(rowid, description) VALUES (new.node_id, new.description);
    END;
    CREATE TRIGGER node_ad AFTER DELETE ON node BEGIN
      INSERT INTO node_fts(node_fts, rowid, description) VALUES ('delete', old.node_id, old.description);
    END;
    PRAGMA user_version = 7")
  (assert-equal "the old index" (found g "staging") '())
  (sqlite-close (graph-store-db g)))
(let ((g (make-graph-store path)))
  (check-json-steps g)
  (assert-equal "a summary is still found" (found g "index") '(6))
  (graph-store-set-groups! g '())
  (assert-equal "and gone from the index when it goes" (found g "index") '())
  (assert-equal "a new step is indexed the same way"
                (begin (graph-store-add-node! g "tool_call" "f {\"a\":\"x\\ndaisy\"}" t0 "f") (found g "daisy")) '(7))
  (sqlite-exec (graph-store-db g) "INSERT INTO node_fts(node_fts) VALUES ('delete-all')")
  (sqlite-close (graph-store-db g)))
(let ((g (make-graph-store path)))
  (assert-equal "opened again, it is not" (found g "staging") '())
  (sqlite-close (graph-store-db g)))
(remove-db path)

(test-exit)
