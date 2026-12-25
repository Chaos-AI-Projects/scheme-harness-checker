;; graph-subgraph.ss
;; Splits the graph memory into groups of related steps and has the
;; agent's own model write each group a short summary.
;;
;; A summary is an index, never a replacement: it names what its group
;; holds and says that details exist, and an exact value is read from the
;; steps. graph-context.ss puts the summaries in context in place of steps
;; the turn's words do not reach.
;;
;; Groups come from Louvain over every edge but two kinds. follows joins
;; all steps in time and recalled joins an input to whatever its context
;; held; with them the groups were time windows, 92-98% of each from one
;; stretch of the history.
;;
;; With --segment input the split runs at the end of a turn once
;; graph-subgraph-every steps are new. It costs no model call. The writing
;; does, and only for a group whose members changed
;; (graph-store-set-groups!).
;;
;; With --segment group the split runs after every reply. Were the writing
;; to follow it, most replies would cost calls. So the writing goes in
;; passes: one begins once graph-subgraph-every steps are new since the last
;; began, takes the summaries that wait then, and works through them over as
;; many replies as it needs. A summary that starts to wait later is left for
;; the next pass.
;;
;; One summary is written outside the passes: that of the group the work has
;; just left (graph-subgraph-leave!).
;;
;; None of graph-subgraphs-refresh!, graph-subgraphs-regroup! and
;; graph-subgraph-leave! raises: a summary is never worth a turn.

(library (scheme-agent graph-subgraph)
  (export graph-summaries?
          graph-subgraphs-refresh!
          graph-subgraphs-regroup!
          graph-subgraph-leave!
          graph-subgraph-split!
          graph-subgraph-every
          graph-subgraph-min-size
          graph-subgraph-batch-limit
          graph-subgraph-line-limit
          graph-subgraph-group-limit
          graph-subgraph-calls-per-turn
          graph-summary-limit
          graph-subgraph-marker)
  (import (chezscheme)
          (scheme-agent graph-store)
          (scheme-agent graph-describe)
          (scheme-agent louvain)
          (scheme-agent util))

  ;; Whether the agent writes summaries and builds its context from them.
  (define graph-summaries? (make-parameter #f))

  (define graph-subgraph-every 50)
  ;; A smaller group is an input and its reply or little more, which its
  ;; own entries tell as briefly as a summary would.
  (define graph-subgraph-min-size 4)
  ;; At most this many groups go in one call, and this many calls in one
  ;; turn. Calls of eight often ran past the 120 s timeout on
  ;; deepseek-v4-pro.
  (define graph-subgraph-batch-limit 4)
  (define graph-subgraph-calls-per-turn 2)
  ;; A group's steps share this many characters of the prompt, and no step
  ;; gets more than graph-subgraph-line-limit of them.
  (define graph-subgraph-group-limit 12000)
  (define graph-subgraph-line-limit 400)
  ;; The model is asked for 300 characters; a longer answer is cut here.
  (define graph-summary-limit 400)

  ;; The system prompt's first sentence. Tests look for it to tell a
  ;; summary call from the turn's own calls.
  (define graph-subgraph-marker
    "You write the index of an agent's memory.")

  (define system-prompt
    (string-append
     graph-subgraph-marker
     " Each group below holds related memory entries. For each group write at most 300"
     " characters of plain text that name every topic in it: the people, things, places and"
     " events, and what kind of detail is recorded about each. Name the facts the user gave,"
     " on the lines marked user, before general chat."
     " The index only tells the agent where to look, so say that a detail exists and leave its value out: \"the code of the user's locker\", never the code."
     " Reply with only a JSON object mapping each group's number, as a string, to its text,"
     " for example {\"12\": \"...\"}."))

  (define (graph-subgraph-split! g)
    (let-values (((large small)
                  (partition (lambda (grp) (>= (length grp) graph-subgraph-min-size))
                             (louvain-groups (graph-store-grouping-edges g)))))
      (graph-store-set-groups! g large small)))

  ;; -------------------------------------------------------------------------
  ;; Writing
  ;; -------------------------------------------------------------------------

  (define (one-line s limit)
    (let ((s (substring s 0 (min limit (string-length s)))))
      (list->string (map (lambda (c) (if (char=? c #\newline) #\space c)) (string->list s)))))

  ;; One group as the model sees it: its number, then a line per step. A
  ;; step a revision hides is left out, since its text no longer holds.
  (define (group-text g id hidden)
    (let* ((members (filter (lambda (m) (not (memv m hidden))) (graph-store-members g id)))
           (limit (min graph-subgraph-line-limit
                       (quotient graph-subgraph-group-limit (max 1 (length members))))))
      (apply string-append (format "\n[~a]\n" id)
             (map (lambda (m)
                    (let ((n (graph-store-get g m)))
                      (format "~a: ~a\n" (graph-node-label n)
                              (one-line (graph-node-description n) limit))))
                  members))))

  (define (warn msg)
    (format (current-error-port)
            "note: a memory summary call failed (~a); its groups are retried in a later turn\n" msg))

  (define (error-text e)
    (if (condition? e)
        (call-with-string-output-port (lambda (p) (display-condition e p)))
        (format "~s" e)))

  ;; Per graph store, for as long as the agent runs: how often each
  ;; unwritten summary has failed. The least failed go first, and one that
  ;; has failed goes in a call of its own, so a group the model cannot
  ;; summarise never fails the others.
  (define failures (make-weak-eq-hashtable))

  (define (failures-of g)
    (or (hashtable-ref failures g #f)
        (let ((h (make-eqv-hashtable)))
          (hashtable-set! failures g h)
          h)))

  ;; The summaries of ids that go in one call.
  (define (batch ids failed)
    (let* ((count (lambda (id) (hashtable-ref failed id 0)))
           (ids (sort (lambda (a b) (or (< (count a) (count b))
                                        (and (= (count a) (count b)) (< a b))))
                      ids)))
      (if (or (null? ids) (> (count (car ids)) 0))
          (list-head ids (min 1 (length ids)))
          (let ((fresh (filter (lambda (id) (= 0 (count id))) ids)))
            (list-head fresh (min graph-subgraph-batch-limit (length fresh)))))))

  (define (blank? s) (for-all char-whitespace? (string->list s)))

  ;; One call, for summaries (waiting g) lists. Returns how many it wrote; 0
  ;; when none waits or the call failed.
  (define (write-once! g client failed waiting)
    (let ((ids '()) (count 0))
      (define (fail! id) (hashtable-update! failed id (lambda (n) (+ n 1)) 0))
      (guard (e (#t (warn (error-text e))
                    (for-each fail! ids)
                    count))
        (set! ids (batch (waiting g) failed))
        (unless (null? ids)
          (let* ((hidden (graph-store-revised-ids g))
                 (answers (or (graph-ask-json client system-prompt
                                (apply string-append "Write the index text of each group below.\n"
                                       (map (lambda (id) (group-text g id hidden)) ids)))
                              (error 'graph-subgraph "the reply held no JSON object"))))
            (for-each
             (lambda (id)
               (let* ((a (json-ref answers (number->string id) #f))
                      ;; Cut first: what is left may be blank.
                      (a (and (string? a) (one-line a graph-summary-limit))))
                 (if (and a (not (blank? a)))
                     (begin
                       (graph-store-set-description! g id a)
                       (hashtable-delete! failed id)
                       (set! count (+ count 1)))
                     (fail! id))))
             ids)))
        count)))

  ;; Writes summaries (waiting g) lists, in up to
  ;; graph-subgraph-calls-per-turn calls. A call that writes nothing is the
  ;; last. Returns how many it wrote.
  (define (write-waiting! g client waiting)
    (let ((failed (failures-of g)))
      (let loop ((left graph-subgraph-calls-per-turn) (total 0))
        (let ((n (if (> left 0) (write-once! g client failed waiting) 0)))
          (if (= n 0) total (loop (- left 1) (+ total n)))))))

  (define-syntax or-warn
    (syntax-rules ()
      ((_ body ...) (guard (e (#t (warn (error-text e)) 0)) body ...))))

  ;; For --segment input. Splits the graph when enough steps are new, then
  ;; writes summaries that wait. Returns how many it wrote. A split counts as
  ;; the start of a pass, for a later run with --segment group.
  (define (graph-subgraphs-refresh! g client)
    (or-warn
      (when (>= (graph-store-unsplit-count g) graph-subgraph-every)
        (graph-subgraph-split! g)
        (graph-store-begin-pass! g))
      (write-waiting! g client graph-store-unwritten)))

  ;; For --segment group. Splits the graph. With summaries on it then begins
  ;; a pass when one is due, and writes summaries of the pass. Returns how
  ;; many it wrote.
  (define (graph-subgraphs-regroup! g client)
    (or-warn
      (graph-subgraph-split! g)
      (if (graph-summaries?)
          (begin
            (when (>= (graph-store-steps-since-pass g) graph-subgraph-every)
              (graph-store-begin-pass! g))
            (write-waiting! g client graph-store-pass-waiting))
          0)))

  ;; Writes the summary of the one group grp, which the work has just left,
  ;; when it changed since it was written. At most one call, and none with
  ;; summaries off. Returns how many summaries it wrote. Like the two above
  ;; it does not raise.
  (define (graph-subgraph-leave! g client grp)
    (or-warn
      (let ((id (and (graph-summaries?) (graph-store-cover-group! g grp graph-subgraph-min-size))))
        (if id (write-once! g client (failures-of g) (lambda (g) (list id))) 0))))

  )
