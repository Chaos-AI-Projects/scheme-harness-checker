;; test-graph-subgraph.ss
;; The graph is split into groups of related steps, and the agent's
;; own model writes each group a short summary at the end of a turn. No
;; Ollama required: embed-server.py fakes /v1/messages and answers from a
;; script the test posts. Needs python3.

(import (chezscheme)
        (scheme-agent agent-loop)
        (scheme-agent graph-store)
        (scheme-agent graph-subgraph)
        (scheme-agent sqlite)
        (scheme-agent llm-client)
        (scheme-agent http)
        (chaos json)
        (tests test-utils))

(define tests-dir
  (let ((dir (path-parent (car (command-line)))))
    (if (string=? dir "") "." dir)))

;; embed-server.py exits when its stdin closes. The close-port at
;; the end keeps this variable read, so the collector never closes the port.
(define server-stdin #f)

(define (start-server)
  (let-values (((to-stdin from-stdout from-stderr pid)
                (open-process-ports (string-append "exec python3 " tests-dir "/embed-server.py")
                                    (buffer-mode line)
                                    (make-transcoder (utf-8-codec)))))
    (set! server-stdin to-stdin)
    (string-append "http://127.0.0.1:" (get-line from-stdout))))

(define base (start-server))
(define client (make-llm-client "fake" base "dummy" 0))

(define (to-json-string obj)
  (call-with-string-output-port (lambda (p) (json-write obj p))))

;; Scripts the model's next replies, one text each.
(define (script-texts! . texts)
  (http-post (string-append base "/script") '()
             (to-json-string
              (map (lambda (t)
                     (vector (cons "content" (list (vector (cons "type" "text") (cons "text" t))))
                             (cons "stop_reason" "end_turn")))
                   texts))))

(define (last-request)
  (json-read (open-string-input-port (cdr (http-get (string-append base "/last") '())))))
(define (last-prompt)
  (json-ref (car (json-ref (last-request) "messages" '())) "content" ""))
;; Marks the last request, so a test can tell whether a call was made.
(define (mark!) (llm-chat client (list (make-message "user" "MARK"))))
(define (called?) (not (equal? (last-prompt) "MARK")))

(define t0 1000000)

;; n steps with these bodies' prefix, each related to the one before it.
;; Returns their ids.
(define (add-chain! g tag n)
  (let loop ((i 0) (prev #f) (acc '()))
    (if (= i n)
        (reverse acc)
        (let ((id (graph-store-add-node! g "input" (format "~a-~a" tag i) t0)))
          (when prev (graph-store-add-edge! g id prev "related" 1.0 t0))
          (loop (+ i 1) id (cons id acc))))))

(define (summary-text g id) (graph-node-description (graph-store-get g id)))

(display "=== scheme-agent graph subgraphs ===\n\n")

(display "Test 1: groups follow what steps are about, not when they came\n")
(let* ((g (make-graph-store ":memory:"))
       (a (add-chain! g "tulip" 4))
       (b (add-chain! g "invoice" 5))
       (c (add-chain! g "lone" 3)))
  (assert-equal "the smallest group is four" graph-subgraph-min-size 4)
  ;; One input recalled everything; follows already joins every step.
  (for-each (lambda (id) (graph-store-add-edge! g (car (last-pair c)) id "recalled" 9.0 t0))
            (append a b))
  (graph-subgraph-split! g)
  (assert-equal "two groups, and the three lone steps are left out"
                (map (lambda (id) (graph-store-members g id)) (graph-store-unwritten g))
                (list a b))
  (assert-equal "the lone steps are still one group, named by its first"
                (map (lambda (id) (graph-store-group g id)) c) (list (car c) (car c) (car c)))
  (let ((ids (graph-store-unwritten g)))
    (graph-subgraph-split! g)
    (assert-equal "splitting again finds the same groups, summaries or not"
                  (map (lambda (id) (graph-store-members g id)) ids) (list a b))
    (assert-equal "and the same summaries" (graph-store-unwritten g) ids)))

(display "\nTest 2: nothing happens until enough steps are new\n")
(define g (make-graph-store ":memory:"))
(define tulips (add-chain! g "tulip" 4))
(define roses (add-chain! g "rose" (- graph-subgraph-every 5)))
(mark!)
(assert-equal "one step short writes nothing" (graph-subgraphs-refresh! g client) 0)
(assert-true "makes no call" (not (called?)))
(assert-equal "and no groups" (graph-store-unwritten g) '())

(display "\nTest 3: the model writes each group's summary\n")
(define last-id (graph-store-add-node! g "reply" "the last step" t0))
(define s1 (+ last-id 1))   ; the summaries' ids: tulips, then the roses
(define rose-groups
  (let ((probe (make-graph-store ":memory:")))
    (add-chain! probe "tulip" 4)
    (add-chain! probe "rose" (- graph-subgraph-every 5))
    (graph-subgraph-split! probe)
    (- (length (graph-store-unwritten probe)) 1)))
(define ids (map (lambda (i) (+ s1 i)) (iota (+ 1 rose-groups))))
(define (answers ids text)
  (to-json-string (list->vector (map (lambda (id) (cons (number->string id) (format "~a ~a" text id))) ids))))
(assert-true (format "there are more groups (~a) than one call takes" (length ids))
             (< graph-subgraph-batch-limit (length ids) (+ 1 (* 2 graph-subgraph-batch-limit))))
(script-texts! (answers ids "index") (answers ids "index"))
(assert-equal "every group is written, in two calls" (graph-subgraphs-refresh! g client) (length ids))
(assert-equal "with the model's text" (map (lambda (id) (summary-text g id)) ids)
              (map (lambda (id) (format "index ~a" id)) ids))
(assert-equal "none waits" (graph-store-unwritten g) '())
(assert-true "the call is a summary call"
             (string-contains (json-ref (last-request) "system" "") graph-subgraph-marker))
(assert-true "it shows a group's steps"
             (for-all (lambda (m) (string-contains (last-prompt)
                                                   (string-append "user: " (graph-node-body (graph-store-get g m)))))
                      (graph-store-members g (car (last-pair ids)))))
(assert-true "under the group's number"
             (string-contains (last-prompt) (format "[~a]" (car (last-pair ids)))))
(assert-true "and no step outside a group" (not (string-contains (last-prompt) "the last step")))
(mark!)
(assert-equal "a second pass has nothing to do" (graph-subgraphs-refresh! g client) 0)
(assert-true "and makes no call" (not (called?)))

(display "\nTest 4: only a changed group is written again\n")
(define more (graph-store-add-node! g "input" "tulip bulbs" t0))
(graph-store-add-edge! g more (car tulips) "related" 1.0 t0)
(do ((i 1 (+ i 1))) ((= i graph-subgraph-every)) (graph-store-add-node! g "input" "alone" t0))
(script-texts! (answers (list s1) "new index"))
(assert-equal "one summary" (graph-subgraphs-refresh! g client) 1)
(assert-equal "is rewritten" (summary-text g s1) (format "new index ~a" s1))
(assert-true "from its new step too" (string-contains (last-prompt) "tulip bulbs"))
(assert-true "the others are not sent" (not (string-contains (last-prompt) "rose-")))
(assert-equal "and keep their text" (summary-text g (+ s1 1)) (format "index ~a" (+ s1 1)))

(display "\nTest 5: a failed call breaks nothing and is tried again\n")
(define (fresh-pair)
  (let ((g (make-graph-store ":memory:")))
    (add-chain! g "tulip" 4)
    (add-chain! g "rose" 4)
    (graph-subgraph-split! g)
    g))
(let* ((g (fresh-pair)) (ids (graph-store-unwritten g)))
  (assert-equal "two groups" (length ids) 2)
  (script-texts! "no object here" (answers ids "late"))
  (assert-equal "nothing is written" (graph-subgraphs-refresh! g client) 0)
  (assert-equal "both still wait" (graph-store-unwritten g) ids)
  (assert-true "a failed call ends the pass"
               (string-contains (last-prompt) "tulip-0"))
  ;; The next pass makes two calls, one group each.
  (assert-equal "the next pass writes the first group" (graph-subgraphs-refresh! g client) 1)
  (assert-equal "alone, so one bad group cannot fail the others" (graph-store-unwritten g) (cdr ids)))
(let* ((g (fresh-pair)) (ids (graph-store-unwritten g)))
  (script-texts! (to-json-string (vector (cons (number->string (car ids)) "  ")
                                         (cons (number->string (cadr ids)) "roses"))))
  (assert-equal "a blank answer is not taken" (graph-subgraphs-refresh! g client) 1)
  (assert-equal "its group waits" (graph-store-unwritten g) (list (car ids))))
(let* ((g (fresh-pair)) (ids (graph-store-unwritten g)))
  (script-texts! (to-json-string (vector (cons (number->string (car ids)) (string-append (make-string graph-summary-limit #\space) "x"))
                                         (cons (number->string (cadr ids)) "roses"))))
  (assert-equal "nor one that is blank once cut, and the rest of its reply is" (graph-subgraphs-refresh! g client) 1)
  (assert-equal "so only its group waits" (graph-store-unwritten g) (list (car ids))))
(let ((g (fresh-pair)))
  (assert-equal "an unreachable model writes nothing"
                (graph-subgraphs-refresh! g (make-llm-client "fake" "http://127.0.0.1:9" "dummy" 0)) 0))

(display "\nTest 6: sizes\n")
(let* ((g (fresh-pair)) (id (car (graph-store-unwritten g))))
  (script-texts! (to-json-string (vector (cons (number->string id) (make-string 900 #\y)))))
  (graph-subgraphs-refresh! g client)
  (assert-equal "a long answer is cut" (string-length (summary-text g id)) graph-summary-limit))
(let ((g (make-graph-store ":memory:")))
  (do ((k 0 (+ k 1))) ((= k 12))
    (let loop ((i 0) (prev #f))
      (when (< i 4)
        (let ((id (graph-store-add-node! g "input"
                    (string-append (format "~a-~a " k i) (make-string 900 (string-ref "abcd" i)) "END") t0)))
          (when prev (graph-store-add-edge! g id prev "related" 1.0 t0))
          (loop (+ i 1) id)))))
  (graph-subgraph-split! g)
  (mark!)
  (script-texts! "{}")
  (graph-subgraphs-refresh! g client)
  (assert-true "a call takes the first groups" (string-contains (last-prompt) "0-0 a"))
  (assert-true (format "and at most ~a of them" graph-subgraph-batch-limit)
               (and (string-contains (last-prompt) (format "user: ~a-0" (- graph-subgraph-batch-limit 1)))
                    (not (string-contains (last-prompt) (format "user: ~a-0" graph-subgraph-batch-limit)))))
  (assert-true "each step is cut to its share"
               (and (not (string-contains (last-prompt) "END"))
                    (<= (string-length (last-prompt))
                        (* graph-subgraph-batch-limit (+ 100 (* 4 (+ 20 graph-subgraph-line-limit))))))))

;; Twelve groups of four; their texts name the group.
(define (twelve)
  (let ((g (make-graph-store ":memory:")))
    (do ((k 0 (+ k 1))) ((= k 12)) (add-chain! g (format "k~a" k) 4))
    (graph-subgraph-split! g)
    g))
(assert-equal "a call takes four groups" graph-subgraph-batch-limit 4)
(assert-equal "a turn makes two calls" graph-subgraph-calls-per-turn 2)
(assert-equal "fifty new steps make a split due" graph-subgraph-every 50)
(assert-equal "a step gets at most 400 characters" graph-subgraph-line-limit 400)
(assert-equal "a group's steps share 12,000" graph-subgraph-group-limit 12000)
(assert-equal "a summary holds 400" graph-summary-limit 400)
(let* ((g (twelve)) (ids (graph-store-unwritten g)))
  (script-texts! (answers ids "a") (answers ids "b") (answers ids "c"))
  (assert-equal "so a turn writes eight" (graph-subgraphs-refresh! g client) 8)
  (assert-equal "the first eight" (graph-store-unwritten g) (list-tail ids 8))
  (assert-true "the prompt finds the user's facts by their label"
               (string-contains (json-ref (last-request) "system" "") "the facts the user gave, on the lines marked user, before general chat. The index only tells the agent where to look, so say that a detail exists and"))
  (assert-true "the prompt shows the form of the reply"
               (string-contains (json-ref (last-request) "system" "") "{\"12\": \"...\"}")))
(let* ((g (make-graph-store ":memory:")) (step (string-append (make-string 300 #\y) "CUT")))
  (define ids (map (lambda (i) (graph-store-add-node! g "input" step t0)) (iota 40)))
  (graph-store-set-groups! g (list ids))
  (mark!)
  (graph-subgraphs-refresh! g client)
  (assert-true "forty steps get 300 characters each"
               (and (string-contains (last-prompt) (string-append "user: " (make-string 300 #\y) "\n"))
                    (not (string-contains (last-prompt) "CUT")))))

(display "\nTest 6b: the least failed groups go first\n")
(let* ((g (twelve)) (ids (graph-store-unwritten g)) (bad (car ids)))
  (script-texts! (answers (list (cadr ids) (caddr ids) (cadddr ids)) "a") (answers (list-head (list-tail ids 4) 4) "b"))
  (assert-equal "a group left out of a reply does not hold up the next call"
                (graph-subgraphs-refresh! g client) 7)
  (assert-equal "and waits" (graph-store-unwritten g) (cons bad (list-tail ids 8))))
(let* ((g (fresh-pair)) (ids (graph-store-unwritten g)))
  (script-texts! "no object" )
  (graph-subgraphs-refresh! g client)                         ; both failed once
  (script-texts! "no object")
  (graph-subgraphs-refresh! g client)                         ; the first, alone, failed again
  (script-texts! (answers ids "late"))
  (graph-subgraphs-refresh! g client)
  (assert-equal "of two that failed, the one that failed less is tried first"
                (graph-store-unwritten g) (list (car ids))))
(let ((g (fresh-pair)))
  (sqlite-exec (graph-store-db g) "DROP TABLE split")
  (assert-equal "an error in the split writes nothing and is not raised" (graph-subgraphs-refresh! g client) 0))

(display "\nTest 7: a revised note is not summarised\n")
(let* ((g (make-graph-store ":memory:")) (ids (add-chain! g "port" 2))
       (old (graph-store-add-node! g "note" "port 5433" t0))
       (new (graph-store-add-node! g "note" "port 6544" t0)))
  (graph-store-add-edge! g old (car ids) "triggered_by" 1.0 t0)
  (graph-store-add-edge! g new (car ids) "triggered_by" 1.0 t0)
  (graph-store-add-edge! g new old "revises" 1.0 t0)
  (graph-store-set-groups! g (list (append ids (list old new))))
  (mark!)
  (graph-subgraphs-refresh! g client)
  (assert-true "the new note is shown" (string-contains (last-prompt) "note: port 6544"))
  (assert-true "the old one is not" (not (string-contains (last-prompt) "5433"))))

(display "\nTest 8: the agent does this at the end of a turn, when it is on\n")
(define (turn on?)
  (let* ((g (make-graph-store ":memory:")))
    (add-chain! g "tulip" graph-subgraph-every)
    (script-texts! "the answer")
    (let ((text (parameterize ((graph-summaries? on?))
                  (agent-run (make-agent client "sys" '() 5 g) "hello"))))
      (list text (> (length (graph-store-unwritten g)) 0)))))
(assert-equal "on" (turn #t) '("the answer" #t))
(assert-equal "off" (turn #f) '("the answer" #f))

(close-port server-stdin)
(test-exit)
