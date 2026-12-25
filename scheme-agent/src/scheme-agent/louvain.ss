;; louvain.ss
;; Splits a weighted undirected graph into groups by the Louvain method
;; (Blondel et al. 2008), for the graph memory's summaries.
;;
;; Each round moves nodes one at a time into the neighbouring group that
;; raises modularity most, until no move helps, then makes each group one
;; node and starts over; it ends when a round moves nothing. Nodes are
;; visited in id order and a tie goes to the group a node is in, then to
;; the smallest group number, so there is no random seed and one graph
;; always gives one answer. Weights are summed exactly, so the order edges
;; come in cannot change a sum, and only a real gain moves a node.

(library (scheme-agent louvain)
  (export louvain-groups louvain-best-group)
  (import (chezscheme))

  ;; From n nodes and edges (a b w) over 0..n-1, a vector of alists from
  ;; neighbour to weight. Parallel edges add up.
  (define (adjacency n edges)
    (let ((tables (make-vector n)))
      (do ((i 0 (+ i 1))) ((= i n)) (vector-set! tables i (make-eqv-hashtable)))
      (for-each (lambda (e)
                  (let ((a (car e)) (b (cadr e)) (w (caddr e)))
                    (define (add! x y)
                      (hashtable-update! (vector-ref tables x) y (lambda (o) (+ o w)) 0))
                    (unless (= a b) (add! a b) (add! b a))))
                edges)
      (vector-map (lambda (h) (vector->list (hashtable-cells h))) tables)))

  ;; The group a node gains the most modularity from. links is an alist from
  ;; group to the weight that joins the node to it, total gives a group's
  ;; summed degree without the node, two-m is twice the graph's weight and
  ;; degree the node's own. home wins a tie, then the smallest group number.
  (define (louvain-best-group links total two-m degree home)
    ;; What joining group c adds to modularity, less terms every
    ;; choice shares, and times a constant.
    (define (gain c w) (- (* w two-m) (* (total c) degree)))
    (let choose ((cs (sort (lambda (a b) (< (car a) (car b))) links))
                 (best home)
                 (most (gain home (let ((l (assv home links))) (if l (cdr l) 0)))))
      (cond ((null? cs) best)
            ((> (gain (caar cs) (cdar cs)) most)
             (choose (cdr cs) (caar cs) (gain (caar cs) (cdar cs))))
            (else (choose (cdr cs) best most)))))

  ;; One round of single moves. loops holds each node's weight to itself.
  ;; Returns the group number of each node, or #f when nothing moved.
  (define (move-nodes n adj loops)
    (let* ((group (list->vector (iota n)))
           (degree (vector-map (lambda (ns l) (+ (* 2 l) (apply + (map cdr ns)))) adj loops))
           (total (vector-copy degree))
           (two-m (apply + (vector->list degree)))
           (moved? #f))
      (let pass ()
        (let ((again? #f))
          (do ((i 0 (+ i 1))) ((= i n))
            (let ((k (vector-ref degree i))
                  (home (vector-ref group i))
                  (links (make-eqv-hashtable)))
              (for-each (lambda (nw)
                          (hashtable-update! links (vector-ref group (car nw))
                                             (lambda (o) (+ o (cdr nw))) 0))
                        (vector-ref adj i))
              (vector-set! total home (- (vector-ref total home) k))
              (let ((best (louvain-best-group (vector->list (hashtable-cells links))
                                              (lambda (c) (vector-ref total c)) two-m k home)))
                (vector-set! total best (+ (vector-ref total best) k))
                (unless (= best home)
                  (vector-set! group i best)
                  (set! again? #t)
                  (set! moved? #t)))))
          (when again? (pass))))
      (and moved? group)))

  ;; edges is a list of (a b weight) with integer ids and positive weights.
  ;; Returns the groups, each a sorted list of ids, by smallest member.
  (define (louvain-groups edges)
    (let* ((nodes (sort < (let ((h (make-eqv-hashtable)))
                            (for-each (lambda (e)
                                        (hashtable-set! h (car e) #t)
                                        (hashtable-set! h (cadr e) #t))
                                      edges)
                            (vector->list (hashtable-keys h)))))
           (index (make-eqv-hashtable)))
      (for-each (lambda (id i) (hashtable-set! index id i)) nodes (iota (length nodes)))
      (let round ((members (list->vector (map list nodes)))
                  (loops (make-vector (length nodes) 0))
                  (edges (map (lambda (e)
                                (list (hashtable-ref index (car e) #f)
                                      (hashtable-ref index (cadr e) #f)
                                      (exact (caddr e))))
                              edges)))
        (let* ((n (vector-length members))
               (group (move-nodes n (adjacency n edges) loops)))
          (if (not group)
              (sort (lambda (a b) (< (car a) (car b)))
                    (map (lambda (m) (sort < m)) (vector->list members)))
              ;; Number the groups by first member and fold each into a node.
              (let ((number (make-eqv-hashtable)))
                (vector-for-each
                 (lambda (c)
                   (unless (hashtable-contains? number c)
                     (hashtable-set! number c (hashtable-size number))))
                 group)
                (let* ((of (lambda (i) (hashtable-ref number (vector-ref group i) #f)))
                       (size (hashtable-size number))
                       (new-members (make-vector size '()))
                       (new-loops (make-vector size 0)))
                  (define (add-loop! c w) (vector-set! new-loops c (+ w (vector-ref new-loops c))))
                  (do ((i 0 (+ i 1))) ((= i n))
                    (vector-set! new-members (of i)
                                 (append (vector-ref members i) (vector-ref new-members (of i))))
                    (add-loop! (of i) (vector-ref loops i)))
                  (let fold ((es edges) (acc '()))
                    (if (null? es)
                        (round new-members new-loops acc)
                        (let ((a (of (caar es))) (b (of (cadar es))) (w (caddar es)))
                          (if (= a b)
                              (begin (add-loop! a w) (fold (cdr es) acc))
                              (fold (cdr es) (cons (list a b w) acc)))))))))))))

  )
