;; graph-describe.ss
;; Generated descriptions for long nodes.
;;
;; A node whose body is over graph-description-limit characters is
;; written with its body's first graph-description-limit characters as a
;; stand-in description and a pending flag (graph-store.ss). At the end
;; of each user turn the agent loop calls graph-describe-pending!, which
;; calls the agent's own model with the oldest pending nodes and asks for
;; a description of each. It calls again, up to
;; graph-describe-calls-per-turn, while a call described something and a
;; node that has not failed still waits. One call per turn could not keep up: a
;; 54-turn run ended 74 nodes behind. The descriptions come from the agent's
;; own model, so the memory needs no second model.
;;
;; No call is made when nothing is pending. A node a call fails to
;; describe (the model is unreachable or too slow, the reply is not a
;; JSON object, its answer for the node is blank or not a string) keeps
;; its stand-in and its pending flag, so a later turn's call lists it
;; again, behind any node that has not failed (see describe-state). Nothing
;; here raises: a failed description call must never break a turn.

(library (scheme-agent graph-describe)
  (export graph-describe-pending!
          graph-describe-batch-limit
          graph-describe-body-limit
          graph-describe-call-limit
          graph-describe-calls-per-turn
          graph-describe-timeout
          graph-describe-marker
          graph-ask-json)
  (import (chezscheme)
          (scheme-agent graph-store)
          (scheme-agent graph-record)
          (scheme-agent llm-client)
          (scheme-agent http)
          (chaos json))

  ;; At most this many pending nodes, oldest first, go in one call. The
  ;; rest wait for a later call.
  (define graph-describe-batch-limit 10)
  ;; A body longer than this is cut before it is sent, so one huge tool
  ;; result cannot overflow the call.
  (define graph-describe-body-limit 20000)
  ;; One call sends at most this many body characters in all, so a run of
  ;; huge tool results cannot overflow the model on every turn and stall
  ;; every node behind them.
  (define graph-describe-call-limit 40000)
  ;; At most this many calls in one turn. The turn's reply is returned only
  ;; after them, and a full call took about 45 s on deepseek-v4-pro, so the
  ;; limit is the smallest that keeps up. Replaying the 54-turn run's nodes,
  ;; one call per turn leaves 46 undescribed at the end and two leave none.
  (define graph-describe-calls-per-turn 2)
  ;; Seconds before the call gives up. The user's reply already exists
  ;; when it runs, so a hung model must not hold it for http-timeout's 600.
  (define graph-describe-timeout (make-parameter 120))
  ;; Room for graph-describe-batch-limit descriptions of
  ;; graph-description-limit characters each.
  (define max-tokens 8192)

  ;; The system prompt's first sentence. Tests look for it to tell a
  ;; description call from the turn's own calls.
  (define graph-describe-marker
    "You write search descriptions for the nodes of an agent's memory graph.")

  (define system-prompt
    (string-append
     graph-describe-marker
     " A later keyword search reads only the description, never the body, so name the"
     " specific things someone would search for: names, paths, numbers, errors and outcomes."
     " Each description is plain text of at most "
     (number->string graph-description-limit)
     " characters. Reply with only a JSON object mapping each node id, as a string, to its"
     " description, for example {\"12\": \"...\"}."))

  (define (cut-body body)
    (if (> (string-length body) graph-describe-body-limit)
        (string-append (substring body 0 graph-describe-body-limit) "\n[truncated]")
        body))

  (define (prompt nodes)
    (call-with-string-output-port
     (lambda (p)
       (display "Describe each node below.\n" p)
       (for-each (lambda (n)
                   ;; A user line recorded as a result is still named an input.
                   (format p "\n[~a] ~a\n~a\n" (graph-node-id n)
                           (if (string=? (graph-node-label n) "user") "input" (graph-node-kind n))
                           (cut-body (graph-node-body n))))
                 nodes))))

  (define (reply-text resp)
    (apply string-append
           (map (lambda (b)
                  (or (and (vector? b)
                           (equal? (content-block-type b) "text")
                           (let ((t (content-block-text b))) (and (string? t) t)))
                      ""))
                (let ((c (response-content resp))) (if (list? c) c '())))))

  ;; The JSON object in text, from its first { to its last }, so a code
  ;; fence or a sentence around it does no harm. #f when there is none or
  ;; it does not parse as an object.
  (define (find-object text)
    (let ((start (let loop ((i 0))
                   (cond ((= i (string-length text)) #f)
                         ((char=? (string-ref text i) #\{) i)
                         (else (loop (+ i 1))))))
          (end (let loop ((i (- (string-length text) 1)))
                 (cond ((< i 0) #f)
                       ((char=? (string-ref text i) #\}) (+ i 1))
                       (else (loop (- i 1)))))))
      (and start end (< start end)
           (guard (e (#t #f))
             (let ((obj (json-read (open-string-input-port (substring text start end)))))
               (and (vector? obj) obj))))))

  (define (blank? s)
    (let loop ((i 0))
      (or (= i (string-length s))
          (and (char-whitespace? (string-ref s i)) (loop (+ i 1))))))

  (define (warn msg)
    (format (current-error-port)
            "note: a node description call failed (~a); its nodes are retried in a later turn\n" msg))

  (define (condition-text e)
    (if (condition? e)
        (call-with-string-output-port (lambda (p) (display-condition e p)))
        (format "~s" e)))

  ;; Per graph store, for as long as the agent runs: the batch size,
  ;; which a whole-call failure halves and an answered call resets; a
  ;; counter of calls; and each node the last call it was in failed to
  ;; describe, keyed by id, valued by that call's number. A failed node
  ;; goes behind every node that has not failed, and among failed nodes
  ;; the one that failed longest ago goes first. So a batch that fails for
  ;; a reason of its own (too slow, refused) cannot stall later nodes.
  (define-record-type describe-state (fields (mutable limit) (mutable calls) failed))
  (define states (make-weak-eq-hashtable))

  (define (state-of g)
    (or (hashtable-ref states g #f)
        (let ((st (make-describe-state graph-describe-batch-limit 0 (make-eqv-hashtable))))
          (hashtable-set! states g st)
          st)))

  ;; Pending ids in the order a call takes them: never-failed oldest
  ;; first, then failed by the call they failed in, then by id.
  (define (ordered g st)
    (let* ((failed (describe-state-failed st))
           (ids (graph-store-pending g))
           (fresh (filter (lambda (id) (not (hashtable-contains? failed id))) ids))
           (stale (filter (lambda (id) (hashtable-contains? failed id)) ids)))
      (append fresh
              (sort (lambda (a b)
                      (let ((ca (hashtable-ref failed a 0)) (cb (hashtable-ref failed b 0)))
                        (or (< ca cb) (and (= ca cb) (< a b)))))
                    stale))))

  ;; The nodes that go in one call, taken in that order: at most the
  ;; state's batch size, and only while their cut bodies fit
  ;; graph-describe-call-limit characters, not counting the cut mark, so
  ;; two cut bodies fill a call. The first is always taken, so a call never
  ;; lists nothing while a node waits.
  (define (batch g st)
    (let loop ((ids (ordered g st)) (k 0) (used 0) (acc '()))
      (if (or (null? ids) (= k (describe-state-limit st)))
          (reverse acc)
          (let* ((n (graph-store-get g (car ids)))
                 (size (min (string-length (graph-node-body n)) graph-describe-body-limit)))
            (if (and (pair? acc) (> (+ used size) graph-describe-call-limit))
                (reverse acc)
                (loop (cdr ids) (+ k 1) (+ used size) (cons n acc)))))))

  ;; The JSON object a model answers prompt with, or #f when its reply held
  ;; none. A failed call raises. graph-subgraph.ss asks this way too.
  (define (graph-ask-json client system prompt)
    (parameterize ((http-timeout (graph-describe-timeout)))
      (find-object
       (reply-text
        (llm-chat-with-system client system (list (make-message "user" prompt)) #f max-tokens)))))

  ;; The model's answers, a JSON object, or #f when the call failed.
  (define (ask client nodes)
    (let ((obj (graph-ask-json client system-prompt (prompt nodes))))
      (unless obj (warn "the reply held no JSON object"))
      obj))

  (define (failed! st n)
    (hashtable-set! (describe-state-failed st) (graph-node-id n) (describe-state-calls st)))

  (define (never-failed-left? g st)
    (exists (lambda (id) (not (hashtable-contains? (describe-state-failed st) id)))
            (graph-store-pending g)))

  ;; One call: asks the model to describe the pending nodes batch picks and
  ;; writes each answer that is a string for a node it was asked about, cut
  ;; to graph-description-limit, unless the cut leaves it blank. Returns how
  ;; many nodes it described, and whether another call this turn is worth
  ;; making: this one described something, and a node that has not failed
  ;; still waits. Any error, from the call or the store, is reported on
  ;; stderr and counted as a failed call.
  (define (describe-once! g st client)
    (let ((count 0)
          (nodes '()))
      (define (call-failed!)
        (for-each (lambda (n) (failed! st n)) nodes)
        (describe-state-limit-set! st (max 1 (quotient (describe-state-limit st) 2)))
        (values count #f))
      (guard (e (#t (warn (condition-text e)) (call-failed!)))
        (set! nodes (batch g st))
        (if (null? nodes)
            (values 0 #f)
            (begin
              (describe-state-calls-set! st (+ 1 (describe-state-calls st)))
              (let ((answers (ask client nodes)))
                (if (not answers)
                    (call-failed!)
                    (begin
                      (describe-state-limit-set! st graph-describe-batch-limit)
                      (for-each
                       (lambda (n)
                         (let* ((a (json-ref answers (number->string (graph-node-id n)) #f))
                                (text (and (string? a)
                                           (substring a 0 (min (string-length a)
                                                               graph-description-limit)))))
                           (if (and text (not (blank? text)))
                               (begin
                                 (graph-store-set-description! g (graph-node-id n) text)
                                 (hashtable-delete! (describe-state-failed st) (graph-node-id n))
                                 (set! count (+ count 1))
                                 (graph-relate! g (graph-node-id n)))
                               (failed! st n))))
                       nodes)
                      (values count (and (> count 0) (never-failed-left? g st)))))))))))

  ;; Describes pending nodes, in up to graph-describe-calls-per-turn calls,
  ;; and returns how many it described. A failed call ends the pass, so a
  ;; model that hangs costs one timeout. Nothing is raised: the agent loop
  ;; calls this after the turn's reply exists, and must still return it.
  (define (graph-describe-pending! g client)
    (let ((st (state-of g)))
      (let loop ((left graph-describe-calls-per-turn) (total 0))
        (let-values (((count more?) (describe-once! g st client)))
          (if (and more? (> left 1))
              (loop (- left 1) (+ total count))
              (+ total count))))))

  )
