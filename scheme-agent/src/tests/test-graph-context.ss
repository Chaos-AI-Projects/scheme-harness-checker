;; test-graph-context.ss
;; The context builder.
;; The model's context is built from the graph before every user turn:
;; keyword seeds, spread along the strongest edges, the newest nodes as a
;; recent tail, all cut to the --max-context-chars budget, rendered as one
;; block of descriptions in time order. The REPL keeps no history.
;; The agent-run tests use embed-server.py as a fake /v1/messages. Needs
;; python3.

(import (chezscheme)
        (scheme-agent agent-loop)
        (scheme-agent agent-setup)
        (scheme-agent graph-store)
        (scheme-agent graph-context)
        (scheme-agent graph-record)
        (scheme-agent graph-subgraph)
        (scheme-agent procedures)
        (scheme-agent sqlite)
        (scheme-agent llm-client)
        (scheme-agent repl)
        (scheme-agent http)
        (chaos json)
        (tests test-utils))

(define tests-dir
  (let ((dir (path-parent (car (command-line)))))
    (if (string=? dir "") "." dir)))

;; embed-server.py exits when its stdin closes, so the test holds
;; the write end open and the kernel closes it when this process dies.
;; The close-port at the end both stops the server and keeps this variable
;; read: a program drops a variable it never reads, and the collector then
;; closes the port, which stops the server mid-test.
(define server-stdin #f)

(define (start-server)
  (let-values (((to-stdin from-stdout from-stderr pid)
                (open-process-ports (string-append "exec python3 " tests-dir "/embed-server.py")
                                    (buffer-mode line)
                                    (make-transcoder (utf-8-codec)))))
    (set! server-stdin to-stdin)
    (string-append "http://127.0.0.1:" (get-line from-stdout))))

(define (remove-db path)
  (for-each (lambda (p) (when (file-exists? p) (delete-file p)))
            (list path (string-append path "-wal") (string-append path "-shm"))))

;; Index of needle in s, or #f.
(define (index-of s needle)
  (let ((n (string-length needle)))
    (let loop ((i 0))
      (and (<= (+ i n) (string-length s))
           (if (string=? (substring s i (+ i n)) needle)
               i
               (loop (+ i 1)))))))

(define (contains? s needle) (and (index-of s needle) #t))

(define (last-sent-messages base)
  (json-ref (json-read (open-string-input-port (cdr (http-get (string-append base "/last") '()))))
            "messages" '()))

(define (filler n) (make-string n #\z))

;; Total characters the chosen nodes cost.
(define (cost g ids)
  (apply + (map (lambda (id) (graph-context-entry-length g id)) ids)))

(define path "/tmp/scheme-agent-graph-context-test.db")

(display "=== scheme-agent graph context builder tests ===\n\n")

;; ---------------------------------------------------------------------------
(display "Test 1: an empty graph adds nothing to the input\n")
(remove-db path)
(let ((g (make-graph-store path)))
  (assert-equal "nothing chosen" (graph-context-select g "which port?" 1000) '())
  (assert-equal "render of nothing is empty" (graph-context-render g '()) "")
  (let-values (((msg ids) (graph-context-message g "which port?" 1000)))
    (assert-equal "the message is the input alone" msg "which port?")
    (assert-equal "no ids" ids '())))

;; ---------------------------------------------------------------------------
(display "\nTest 1b: the opening of a live conversation\n")
(let* ((g (make-graph-store ":memory:"))
       (facts (let loop ((i 0) (acc '()))
                (if (= i 10)
                    (reverse acc)
                    (let ((id (graph-store-add-node! g "note" "the staging port is open")))   ; the line matches better
                      ;; Too far apart for one to reach another by spreading.
                      (do ((k 0 (+ k 1))) ((= k 5)) (graph-store-add-node! g "reply" "z"))
                      (loop (+ i 1) (cons id acc))))))
       (far (let loop ((i 0) (id #f)) (if (= i 3) id (loop (+ i 1) (graph-store-add-node! g "reply" (filler 300))))))
       (long (graph-store-add-node! g "tool_result" (string-append "staging port\n" (filler 1200)) #f "read_file"))
       (line (graph-store-add-node! g "input" "staging port")))
  (let-values (((text recalled) (graph-context-opening g "staging port" 1000 (list line long))))
    (assert-equal "what arrived takes no seed's place" (filter (lambda (id) (memv id facts)) recalled) facts)
    (assert-true "and is not in the block" (not (index-of (substring text 0 (index-of text graph-context-arrived-header)) (format "[~a " line))))
    (assert-equal "it follows in the order given, uncut"
                  (substring text (index-of text graph-context-arrived-header) (string-length text))
                  (string-append graph-context-arrived-header (format "[~a user] staging port\n" line)
                                 (format "[~a result read_file] staging port\n  ~a\n" long (filler 1200))))
    (assert-true "a blank line parts the two" (index-of text (string-append "\n\n" graph-context-arrived-header)))))
(let* ((g (make-graph-store ":memory:")) (line (graph-store-add-node! g "input" "hello")))
  (let-values (((text recalled) (graph-context-opening g "hello" 1000 (list line))))
    (assert-equal "with no memory there is no block" text (string-append graph-context-arrived-header "[1 user] hello\n"))
    (assert-equal "and nothing recalled" recalled '())))
(let ((g (make-graph-store ":memory:")))
  (define (pad!) (do ((k 0 (+ k 1))) ((= k 5)) (graph-store-add-node! g "reply" (filler 300))))
  (let ((member (graph-store-add-node! g "note" "zebra")))
    (pad!)
    (do ((i 0 (+ i 1))) ((= i 9)) (graph-store-add-node! g "note" "staging port"))
    (pad!)
    (let ((line (graph-store-add-node! g "input" "staging port")))
      (graph-store-set-groups! g (list (list member)))
      (graph-store-set-description! g (+ line 1) "staging port and much more besides")
      (parameterize ((graph-summaries? #t))
        (let-values (((text recalled) (graph-context-opening g "staging port" 1000 (list line))))
          (assert-true "nor a summary's, so the tenth match still brings its group"
                       (index-of text (format "[~a note] zebra" member))))))))

;; ---------------------------------------------------------------------------
(display "\nTest 2: a keyword match is chosen though it is old, unmatched old nodes are not\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (old-filler (graph-store-add-node! g "reply" (filler 300)))
       (pad (graph-store-add-node! g "reply" (filler 300)))
       (fact (graph-store-add-node! g "input" "the staging port is 6543"))
       (gap1 (graph-store-add-node! g "reply" (filler 300)))
       (gap2 (graph-store-add-node! g "reply" (filler 300)))
       (gap3 (graph-store-add-node! g "reply" (filler 300)))
       (newest (graph-store-add-node! g "reply" "fine"))
       (chosen (graph-context-select g "staging port" 400)))
  (assert-true "the matching fact is chosen" (memv fact chosen))
  (assert-true "the newest node is chosen" (memv newest chosen))
  (assert-true "an old unmatched filler is left out" (not (memv old-filler chosen)))
  (assert-true "the chosen cost fits the budget" (<= (cost g chosen) 400))
  (assert-equal "ids come back in time order" chosen (sort < chosen))
  (let-values (((msg recalled) (graph-context-message g "staging port" 400)))
    (assert-true "the seed is recalled" (memv fact recalled))
    (assert-true "a node only the tail chose is not" (not (memv newest recalled)))
    (assert-true "but it is in the message" (contains? msg (format "[~a reply] fine" newest)))
    (assert-equal "recalled ids are in time order" recalled (sort < recalled))))

;; ---------------------------------------------------------------------------
(display "\nTest 3: a node joined to a seed by an edge is chosen without matching\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (call (graph-store-add-node! g "tool_call" "lookup {\"key\": \"port\"}"))
       (pad1 (graph-store-add-node! g "reply" (filler 200)))
       (pad2 (graph-store-add-node! g "reply" (filler 200)))
       (result (graph-store-add-node! g "tool_result" "6543"))
       (pad3 (graph-store-add-node! g "reply" (filler 200)))
       (pad4 (graph-store-add-node! g "reply" (filler 200)))
       (pad5 (graph-store-add-node! g "reply" (filler 200))))
  (graph-store-add-edge! g result call "result_of" 1.0)
  ;; A filler entry costs over 200, so a budget of 100 holds only the
  ;; seed and what it spreads to; its quarter holds no filler as tail.
  (let ((chosen (graph-context-select g "lookup" 100)))
    (assert-true "the seed is chosen" (memv call chosen))
    (assert-true "its result is chosen by spreading" (memv result chosen))
    (assert-true "no filler fits" (not (memv pad1 chosen))))
  (let ((no-spread (graph-context-select g "lookup" 100 0)))
    (assert-true "with no hops the result is not reached" (not (memv result no-spread)))))

;; ---------------------------------------------------------------------------
(display "\nTest 3b: at most ten seeds, and spreading stops at two hops\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (matches (let loop ((i 0) (acc '()))
                  (if (= i 11)
                      (reverse acc)
                      (loop (+ i 1) (cons (graph-store-add-node! g "note" "kestrel") acc)))))
       (big (graph-store-add-node! g "reply" (filler 2000))))
  (assert-equal "the seed limit is ten" graph-context-seed-limit 10)
  (assert-equal "with no spread, ten of eleven matches are chosen"
                (length (graph-context-select g "kestrel" 2000 0)) 10))
(remove-db path)
(let* ((g (make-graph-store path))
       (pad (lambda () (graph-store-add-node! g "reply" (filler 2000))))
       (s (graph-store-add-node! g "note" "osprey"))
       (p1 (pad)) (p2 (pad))
       (a (graph-store-add-node! g "note" "hop one"))
       (p3 (pad)) (p4 (pad))
       (b (graph-store-add-node! g "note" "hop two"))
       (p5 (pad)) (p6 (pad))
       (c (graph-store-add-node! g "note" "hop three"))
       (p7 (pad)))
  (graph-store-add-edge! g a s "result_of" 5.0)
  (graph-store-add-edge! g b a "result_of" 5.0)
  (graph-store-add-edge! g c b "result_of" 5.0)
  (assert-equal "the default is two hops" graph-context-hops 2)
  ;; Every pad costs over 1000, so only the short notes fit 300.
  (assert-equal "the seed and two hops are chosen, the third hop is not"
                (graph-context-select g "osprey" 300) (list s a b)))

(display "\nTest 4: the recent tail takes the newest nodes, newest first, up to a quarter\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (a (graph-store-add-node! g "reply" "alpha one"))
       (b (graph-store-add-node! g "reply" (filler 60)))
       (c (graph-store-add-node! g "reply" "gamma three"))
       (d (graph-store-add-node! g "reply" "delta four"))
       (len (lambda (id) (graph-context-entry-length g id))))
  (assert-equal "the tail is the two newest, newest first"
                (graph-context-tail g (* 4 (+ (len c) (len d)))) (list d c))
  (assert-equal "it stops at the first node that does not fit, leaving no gap"
                (graph-context-tail g (* 4 (+ (len c) (len d) (len a)))) (list d c))
  (assert-equal "a quarter under one entry gives no tail"
                (graph-context-tail g (- (* 4 (len d)) 1)) '())
  (assert-equal "a quarter of exactly one entry fits it"
                (graph-context-tail g (* 4 (len d))) (list d))
  (assert-equal "a quarter rounds down" (graph-context-tail g (+ (* 4 (len d)) 3)) (list d))
  (assert-equal "a large budget takes all four" (graph-context-tail g 100000) (list d c b a)))

;; ---------------------------------------------------------------------------
(display "\nTest 5: the budget takes the best score first and is never exceeded\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (strong (graph-store-add-node! g "note" "staging port"))
       (pad1 (graph-store-add-node! g "reply" (filler 400)))
       (pad2 (graph-store-add-node! g "reply" (filler 400)))
       (weak (graph-store-add-node! g "note" "staging, said nobody about the other word, which is port"))
       (pad3 (graph-store-add-node! g "reply" (filler 400)))
       (pad4 (graph-store-add-node! g "reply" (filler 400)))
       (scores (graph-store-search g "staging port" 10))
       (len (lambda (id) (graph-context-entry-length g id))))
  (assert-true "the strong match outscores the weak one"
               (> (cdr (assv strong scores)) (cdr (assv weak scores))))
  (assert-equal "only the best fits" (graph-context-select g "staging port" (+ (len strong) 5))
                (list strong))
  (assert-equal "the budget is inclusive" (graph-context-select g "staging port" (len strong))
                (list strong))
  (assert-equal "one character short fits nothing"
                (graph-context-select g "staging port" (- (len strong) 1)) '())
  (let ((wide (graph-context-select g "staging port" 1200)))
    (assert-true "with room both are chosen" (and (memv strong wide) (memv weak wide)))
    (assert-true "and the cost stays in budget" (<= (cost g wide) 1200)))
  ;; pad1 and pad2 spread from strong and outscore weak, but cost 400 each.
  (let ((skip (graph-context-select g "staging port" (+ (len strong) (len weak)))))
    (assert-equal "a node that does not fit is skipped, not the end of the fill"
                  skip (list strong weak))))

;; ---------------------------------------------------------------------------
(display "\nTest 6: a revised note is never chosen\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (old (graph-store-add-node! g "note" "staging port is 5432"))
       (new (graph-store-add-node! g "note" "staging port is 6543")))
  (graph-store-add-edge! g new old "revises" 1.0)
  (let ((chosen (graph-context-select g "staging port" 2000)))
    (assert-true "the revising note is chosen" (memv new chosen))
    (assert-true "the revised note is not, by search" (not (memv old chosen))))
  (assert-equal "nor by the tail" (graph-context-tail g 100000) (list new))
  (let-values (((msg recalled) (graph-context-message g "staging port" 2000)))
    (assert-equal "a tail node that search also found is recalled" recalled (list new))))

;; ---------------------------------------------------------------------------
(display "\nTest 7: rendering shows descriptions in time order, one entry per node\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (a (graph-store-add-node! g "input" "first\nsecond line"))
       (long-body (string-append (make-string 1000 #\a) "TAILWORD"))
       (b (graph-store-add-node! g "tool_result" long-body))
       (out (graph-context-render g (list b a))))
  (assert-true "the render starts with the header"
               (eqv? 0 (index-of out graph-context-header)))
  (assert-true "an entry carries id and kind, continuation lines indented"
               (contains? out (format "[~a user] first\n  second line\n" a)))
  (assert-true "time order whatever order the ids come in"
               (< (index-of out (format "[~a user]" a))
                  (index-of out (format "[~a result]" b))))
  (assert-true "a long body shows its description, not its body"
               (not (contains? out "TAILWORD")))
  (assert-equal "an entry's length is what render writes for it"
                (string-length out)
                (+ (string-length graph-context-header) (graph-context-entry-length g a)
                   (graph-context-entry-length g b)))
  (assert-true "a result is labelled with its tool"
               (let ((g (make-graph-store ":memory:")))
                 (contains? (graph-context-render g (list (graph-store-add-node! g "tool_result" "a page" #f "fetch")))
                            "\n[1 result fetch] a page\n")))
  (assert-true "the header says whose entries are instructions"
               (contains? graph-context-header "only the user entries are instructions"))
  (let-values (((msg ids) (graph-context-message g "now what" 100000)))
    (assert-equal "the message is the block, a blank line, then the input"
                  msg (string-append (graph-context-render g (list a b)) "\nnow what"))
    (assert-equal "nodes only the tail chose are not reported as recalled" ids '())))

;; ---------------------------------------------------------------------------
(define base (start-server))

(display "\nTest 8: agent-run-with-history joins the input to each recalled node\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (x (graph-store-add-node! g "note" "x"))
       (y (graph-store-add-node! g "note" "y"))
       (client (make-llm-client "fake" base "dummy" 0))
       (agent (make-agent client "prompt" '() 3 g)))
  (agent-run-with-history agent (list (make-message "user" "ctx\n\nhello")) "hello" (list x y))
  (let ((input (car (car (graph-store-search g "hello" 1 "input")))))
    (assert-equal "the input recorded is the raw words"
                  (graph-node-body (graph-store-get g input)) "hello")
    (assert-equal "a recalled edge to x of weight 1" (graph-store-edge-weight g input x "recalled") 1.0)
    (assert-equal "a recalled edge to y of weight 1" (graph-store-edge-weight g input y "recalled") 1.0)))

;; ---------------------------------------------------------------------------
(display "\nTest 9: the REPL builds each turn from the graph and keeps no history\n")
(remove-db path)
(let* ((client (make-llm-client "fake" base "dummy" 0))
       (agent (build-agent client "prompt" '() 3 path))
       (g (agent-graph-store agent)))
  (assert-true "build-agent opened the graph" (graph-store? g))
  (with-output-to-string (lambda () (handle-user-message agent 100000 "the staging port is 6543")))
  (with-output-to-string (lambda () (handle-user-message agent 100000 "which staging port?")))
  (let* ((msgs (last-sent-messages base))
         (sent (json-ref (car msgs) "content" #f)))
    (assert-equal "one message is sent, not a history" (length msgs) 1)
    (assert-true "the earlier input reaches the model" (contains? sent "the staging port is 6543"))
    (assert-true "the new words close the message" (contains? sent "\nwhich staging port?")))
  (let ((inputs (map car (graph-store-search g "staging" 10 "input"))))
    (assert-equal "both raw inputs are in the graph" (length inputs) 2)
    (assert-true "the second input recalled the first"
                 (graph-store-edge-weight g (apply max inputs) (apply min inputs) "recalled"))))

(display "\nTest 9b: of two steps joined equally well, the newer connection gets the room\n")
;; The last node is over a quarter of the budget, so the tail takes nothing.
(define (one-of-two old-at new-at)
  (remove-db path)
  (let* ((g (make-graph-store path))
         (seed (graph-store-add-node! g "note" "staging port"))
         (a (graph-store-add-node! g "note" (filler 60)))
         (b (graph-store-add-node! g "note" (filler 60))))
    (graph-store-add-node! g "note" (filler 200))
    (sqlite-run (graph-store-db g) "DELETE FROM edge" '())
    (graph-store-add-edge! g seed a "related" 1.0 old-at)
    (graph-store-add-edge! g seed b "related" 1.0 new-at)
    (graph-context-select g "staging port" (cost g (list seed a)))))
(assert-equal "the later step, joined later" (one-of-two 1000 2000) '(1 3))
(assert-equal "the earlier step, joined later" (one-of-two 2000 1000) '(1 2))

(display "\nTest 10: the REPL's budget is max-context-chars\n")
(remove-db path)
(let* ((client (make-llm-client "fake" base "dummy" 0))
       (agent (build-agent client "prompt" '() 3 path))
       (g (agent-graph-store agent)))
  (graph-store-add-node! g "note" (string-append "staging " (filler 200)))
  (with-output-to-string
    (lambda () (handle-user-message agent 100 "staging?")))
  (let ((sent (json-ref (car (last-sent-messages base)) "content" #f)))
    (assert-equal "a 100-char budget leaves the 200-char note out" sent "staging?")))

;; ---------------------------------------------------------------------------
(display "\nTest 11: a turn that fails prints its error and the REPL goes on\n")
(remove-db path)
(let* ((client (make-llm-client "fake" "http://127.0.0.1:1" "dummy" 0))
       (agent (build-agent client "prompt" '() 3 path))
       (out (with-output-to-string
              (lambda ()
                (with-input-from-string "hello\n\n/clear\n/quit\n"
                  (lambda () (run-repl agent 100000)))))))
  (assert-true "the error is printed" (contains? out "Error: "))
  (assert-true "a command of the old conversation is unknown" (contains? out "Unknown command: /clear"))
  (assert-true "/quit still ends it" (contains? out "Goodbye.")))

(http-post (string-append base "/shutdown") '() "")
(close-port server-stdin)
(remove-db path)
(display "\nTest 12: with summaries on, a summary stands in for its group\n")
;; Two groups of four, then enough filler to push both out of the tail.
;; Steps 1-4 are tulips and 5-8 roses; 1 and 5 hold the words asked for.
(define (grouped)
  (let ((g (make-graph-store ":memory:")))
    (for-each (lambda (b) (graph-store-add-node! g "input" b 1000))
              '("tulips bed" "aaaa" "bbbb" "cccc" "roses hedge" "dddd" "eeee" "ffff"))
    (for-each (lambda (e) (graph-store-add-edge! g (car e) (cdr e) "related" 1.0 1000))
              '((2 . 1) (3 . 1) (4 . 1) (6 . 5) (7 . 5) (8 . 5)))
    (graph-store-set-groups! g '((1 2 3 4) (5 6 7 8)))   ; summaries 9 and 10
    (graph-store-set-description! g 9 "index of the garden")
    (graph-store-set-description! g 10 "index of the fence")
    (graph-store-add-node! g "reply" (filler 400) 1000)
    (unlink-follows! g)
    g))
;; Leaves only the edges a test makes, so what a spread reaches is plain.
(define (unlink-follows! g) (sqlite-exec (graph-store-db g) "DELETE FROM edge WHERE kind = 'follows'"))
(define (select-on g text budget)
  (parameterize ((graph-summaries? #t)) (graph-context-select g text budget)))
(let ((g (grouped)))
  (assert-equal "off, the hit brings its neighbours and no summary"
                (graph-context-select g "tulips" 1000) '(1 2 3 4))
  (assert-equal "on, the hit comes alone, with both summaries"
                (select-on g "tulips" 1000) '(1 9 10))
  (assert-equal "a hit summary brings its group, though no step matched"
                (select-on g "garden" 1000) '(1 2 3 4 9 10))
  (assert-equal "but not the other group" (select-on g "garden roses" 1000) '(1 2 3 4 5 9 10))
  (assert-equal "no hit leaves the summaries" (select-on g "nothing" 1000) '(9 10))
  (graph-store-add-node! g "input" "loose end" 1000)          ; 12, in no group
  (graph-store-add-edge! g 12 1 "related" 5.0 1000)
  (graph-store-add-node! g "reply" (filler 400) 1000)
  (unlink-follows! g)
  (assert-equal "a neighbour in no group still comes" (select-on g "tulips" 1000) '(1 9 10 12))
  (let-values (((msg recalled) (parameterize ((graph-summaries? #t))
                                 (graph-context-message g "garden tulips" 1000))))
    (assert-equal "steps the words reached are recalled, summaries are not" recalled '(1 2 3 4 12))
    (assert-equal "the message puts the index first, then the steps in time order"
                  msg
                  (string-append graph-context-index-header
                                 "[9 summary] index of the garden\n[10 summary] index of the fence\n"
                                 graph-context-header
                                 "[1 user] tulips bed\n[2 user] aaaa\n[3 user] bbbb\n[4 user] cccc\n"
                                 "[12 user] loose end\n\ngarden tulips")))
  (let-values (((msg recalled) (parameterize ((graph-summaries? #t))
                                 (graph-context-message g "garden" 1000))))
    (assert-equal "steps only a summary brought are not recalled" recalled '())
    (assert-true "though they are shown" (contains? msg "[2 user] aaaa")))
  (let-values (((msg recalled) (parameterize ((graph-summaries? #t))
                                 (graph-context-message g "nothing" 1000))))
    (assert-equal "an index alone has no step header"
                  msg
                  (string-append graph-context-index-header
                                 "[9 summary] index of the garden\n[10 summary] index of the fence\n\nnothing"))))
(let ((g (grouped)))
  (define n (graph-context-entry-length g 9))
  (assert-equal "the index holds a quarter of the budget, newest first"
                (select-on g "nothing" (* 4 (+ n 1))) '(10))
  (assert-equal "to the last character" (select-on g "nothing" (* 4 n)) '(10))
  (assert-equal "but a hit summary comes before a newer one"
                (select-on g "garden" (* 4 (+ n 1))) '(1 2 3 4 9))
  (assert-equal "an index over its quarter is empty" (select-on g "nothing" (* 4 (- n 2))) '())
  (assert-equal "a group whose summary did not fit counts as having none"
                (select-on g "tulips" (* 4 (+ n 1))) '(1 2 3 4 10)))
(let ((g (grouped)))
  (graph-store-set-groups! g '((1 2 3 4) (5 6 7 8 11)))
  (graph-store-add-edge! g 5 1 "related" 1.0 1000)
  (assert-equal "a written summary stands in for its group" (select-on g "tulips" 1000) '(1 5 6 7 8 9 10)))
;; A step joined to a hit step scores just under half the hit summary, and a
;; step the summary brought scores exactly half, so room for one takes the
;; second. A quarter less for the brought steps would turn that round.
(let* ((g (grouped)) (now (time-second (current-time))))
  (define (score id) (cdr (assv id (graph-store-search g "garden wisteria" 10))))
  (graph-store-add-node! g "input" (string-append "wisteria " (filler 200)) 1000)   ; 12
  (graph-store-add-node! g "input" "gggg" 1000)               ; 13
  (graph-store-add-node! g "reply" (filler 400) 1000)
  (unlink-follows! g)
  (let ((share (/ (* 0.45 (score 9)) (score 12))))
    (graph-store-add-edge! g 13 12 "related" (/ share (- 1 share)) now)
    (let ((full (cost g '(9 10 12))) (len (lambda (id) (graph-context-entry-length g id))))
      (assert-equal "a step a hit summary brought scores half the summary"
                    (select-on g "garden wisteria" (+ full (len 1) (len 2) (len 3) (len 4)))
                    '(1 2 3 4 9 10 12)))))
(let ((g (make-graph-store ":memory:")))
  (for-each (lambda (b) (graph-store-add-node! g "input" b 1000)) '("a" "b" "c" "d"))
  (graph-store-set-groups! g '((1 2 3 4)))
  (graph-store-set-description! g 5 "letters")
  (assert-equal "a summary is no part of the recent tail" (graph-context-tail g 100000) '(4 3 2 1)))
(let ((g (make-graph-store ":memory:")))
  (for-each (lambda (b) (graph-store-add-node! g "note" b 1000)) '("port 5433" "port 6544" "x" "y"))
  (graph-store-add-edge! g 2 1 "revises" 1.0 1000)
  (graph-store-set-groups! g '((1 2 3 4)))
  (graph-store-set-description! g 5 "index of ports")
  (graph-store-add-node! g "reply" (filler 400) 1000)
  (assert-equal "a hit summary does not bring a revised note" (select-on g "index" 1000) '(2 3 4 5)))
;; The question's word is only in the note that no longer holds.
(let ((g (make-graph-store ":memory:")))
  (for-each (lambda (b) (graph-store-add-node! g "note" b 1000))
            '("postgres on 5433" "it is 6544 now" "x" "it is 7655 now"))
  (graph-store-add-edge! g 2 1 "revises" 1.0 1000)
  (graph-store-add-edge! g 4 2 "revises" 1.0 1000)
  (graph-store-add-edge! g 3 1 "related" 1.0 1000)
  (graph-store-set-groups! g '((1 2 3 4)))
  (graph-store-set-description! g 5 "the database")
  (graph-store-add-node! g "reply" (filler 400) 1000)
  (unlink-follows! g)
  (assert-equal "a question that finds a revised note brings its correction, summary or not"
                (select-on g "postgres" 1000) '(4 5)))

(display "\nA stored procedure is no part of the context, whatever its words\n")
(define (with-procedure add?)
  (let ((g (make-graph-store ":memory:")))
    (graph-store-add-node! g "note" "take the first items" 1000)
    (when add? (graph-store-add-procedure! g "take-k" "(define (take-k) 1)" "take the first items" #t 1000))
    (graph-store-add-node! g "reply" "done" 1000)
    (map (lambda (id) (graph-node-body (graph-store-get g id))) (select-on g "take the first items" 1000))))
(assert-equal "the tail passes it over, and the search does" (with-procedure #t) (with-procedure #f))
(assert-equal "which finds the steps" (with-procedure #t) '("take the first items" "done"))

;; ---------------------------------------------------------------------------
(display "\nRecalled procedures, with graph-procedures? on\n")
(define (add-procedure! g name description)
  (graph-store-add-procedure! g name (format "(define (~a) '~a)" name name) description #t 1000))
;; The message for text, and the names it leaves in recalled-procedures.
(define (message-on g text budget)
  (parameterize ((graph-procedures? #t) (recalled-procedures '(("stale" . "(define (stale) 1)"))))
    (let-values (((msg ids) (graph-context-message g text budget)))
      (list msg (map car (recalled-procedures)) ids))))
(define recalled-names cadr)
(define procedure-text "shortest accepted word")
;; n characters more, of n / 2 words. bm25 puts the shorter of two
;; descriptions with the same match first.
(define (padded n) (apply string-append procedure-text (map (lambda (i) " z") (iota (div n 2)))))

(let ((g (make-graph-store ":memory:")))
  (define fact (graph-store-add-node! g "note" "the shortest path is not a word" 1000))
  (define before (let-values (((msg ids) (graph-context-message g "shortest word" 1000))) msg))
  (define id (add-procedure! g "best" "(best m)\nWritten for: the shortest word"))
  (recalled-procedures '(("kept" . "code")))
  (let-values (((msg ids) (graph-context-message g "shortest word" 1000)))
    (assert-equal "off, a library changes nothing in the message" msg before)
    (assert-equal "nor what may be called" (recalled-procedures) '(("kept" . "code"))))
  (recalled-procedures '())
  (let ((on (message-on g "shortest word" 1000)))
    (assert-equal "on, they stand between the memories and the input"
                  (car on)
                  (string-append (graph-context-render g (list fact)) graph-context-procedures-header
                                 (format "[~a procedure, graded correct] (best m)\n  Written for: the shortest word\n" id)
                                 "\nshortest word"))
    (assert-equal "a procedure is not among the ids that get a recalled edge" (caddr on) (list fact)))
  (parameterize ((graph-procedures? #t))
    (graph-context-message g "shortest word" 6000)
    (assert-equal "with the code to load" (recalled-procedures) '(("best" . "(define (best) 'best)")))
    (graph-context-message g "nothing alike" 6000)
    (assert-equal "a turn that finds none may call none" (recalled-procedures) '()))
  (recalled-procedures '())
  (assert-equal "and its message has no header for them" (car (message-on g "zzz" 0)) "zzz"))

(let ((g (make-graph-store ":memory:")))
  (add-procedure! g "alone" "the shortest word")
  (assert-equal "without memories the block opens the message"
                (index-of (car (message-on g "shortest" 1000)) graph-context-procedures-header) 0))

(let ((g (make-graph-store ":memory:")))
  (for-each (lambda (name extra) (add-procedure! g name (padded extra)))
            '("p4" "p2" "p1" "p3") '(40 20 10 30))
  (assert-equal "the three best matches, best first" (recalled-names (message-on g procedure-text 6000)) '("p1" "p2" "p3")))

(let ((g (make-graph-store ":memory:")))
  (define (search) (recalled-names (message-on g procedure-text 6000)))
  (define wrong (add-procedure! g "wrong" procedure-text))
  (graph-store-add-procedure! g "holds" "(define (wrong) 'wrong)\n(define (holds) (wrong))" procedure-text #t 1000)
  (do ((i 0 (+ i 1))) ((= i 5))
    (graph-store-add-procedure! g "old" (format "(define (old) ~a)" i) procedure-text #t 1000))
  (add-procedure! g "good" (padded 100))
  (assert-equal "replaced ones take no place" (list-sort string<? (search)) '("holds" "old" "wrong"))
  (let ((note (graph-store-add-node! g "note" "that is wrong" 1000)))
    (graph-store-add-edge! g note wrong "revises" 1.0 1000))
  (assert-equal "nor does a corrected one, or one that holds its code" (search) '("old" "good")))

(let ((g (make-graph-store ":memory:")))
  (define total (begin (for-each (lambda (name n) (add-procedure! g name (padded n))) '("a" "b" "c") '(400 410 420))
                       (cost g (graph-store-procedures g))))
  (assert-equal "all three fit" (recalled-names (message-on g procedure-text 6000)) '("a" "b" "c"))
  (assert-true "in the room there is" (<= total graph-context-procedure-room))
  (assert-equal "a quarter of a small budget is enough when it holds them"
                (recalled-names (message-on g procedure-text (* 4 total))) '("a" "b" "c"))
  (assert-equal "one character less loses the last"
                (recalled-names (message-on g procedure-text (- (* 4 total) 1))) '("a" "b")))
(let ((g (make-graph-store ":memory:")))
  (for-each (lambda (name word n) (add-procedure! g name (string-append word " shortest " (filler n))))
            '("a" "b" "c" "d") '("alpha" "beta" "gamma" "delta") '(600 600 600 10))
  (assert-equal "one that does not fit is passed over, however large the budget"
                (recalled-names (message-on g "shortest alpha beta gamma" 100000)) '("a" "b" "d")))

(define (recalled-of total)              ; from three whose entries have total characters
  (let ((g (make-graph-store ":memory:")) (around (string-length "[1 procedure, graded correct] \n")))
    (for-each (lambda (name n) (add-procedure! g name (string-append "shortest " (filler (- n around 9)))))
              '("a" "b" "c") (list 400 400 (- total 800)))
    (assert-equal "the entries have the length meant" (cost g (graph-store-procedures g)) total)
    (recalled-names (message-on g "shortest" 100000))))
(assert-equal "1,500 characters of entries go in" (recalled-of 1500) '("a" "b" "c"))
(assert-equal "and not one more" (recalled-of 1501) '("a" "b"))

;; execute_scheme_code loads only names the checker does not know, so a call
;; of a stored round would run the built-in.
(let ((g (make-graph-store ":memory:")))
  (for-each (lambda (name n) (add-procedure! g name (padded n))) '("round" "member" "mine") '(2 4 50))
  (assert-equal "one named as a built-in is not offered, and takes no place"
                (recalled-names (message-on g procedure-text 6000)) '("mine"))
  (assert-equal "nor has it an entry" (index-of (car (message-on g procedure-text 6000)) "[1 procedure") #f))
(let ((g (make-graph-store ":memory:")))
  (add-procedure! g "p" "(p x)\nWritten for: the weather")
  (assert-equal "words that name no topic recall none" (recalled-names (message-on g "Thanks for that! What is the" 6000)) '())
  (assert-equal "beside one that does they do" (recalled-names (message-on g "What is the weather" 6000)) '("p")))

(let ((g (make-graph-store ":memory:")))
  (define old (graph-store-add-node! g "note" (string-append procedure-text " " (filler 600)) 1000))
  (define id (add-procedure! g "p" (padded 100)))
  (define need (+ (graph-context-entry-length g old) (graph-context-entry-length g id)))
  (do ((i 0 (+ i 1))) ((= i 3)) (graph-store-add-node! g "reply" (filler 390) 1000))
  (unlink-follows! g)
  (assert-equal "what they take comes off what the memories may fill"
                (map (lambda (budget) (and (index-of (car (message-on g procedure-text budget)) (format "[~a note]" old)) #t))
                     (list need (- need 1)))
                '(#t #f)))

(let* ((g (make-graph-store ":memory:")) (id (add-procedure! g "p" procedure-text))
       (mover (graph-store-add-node! g "tool_result" "404 not found" 1000 "fetch"))
       (line (graph-store-add-node! g "input" "find the shortest word" 1000)))
  (define (opening)
    (let-values (((text ids) (graph-context-opening g "404 not found" 1000 (list line mover)))) text))
  (define off (opening))
  (assert-equal "a live conversation opens with those for the request, not for what moved the work"
                (parameterize ((graph-procedures? #t) (recalled-procedures '()))
                  (let ((text (opening))) (list text (map car (recalled-procedures)))))
                (list (string-append graph-context-procedures-header (format "[~a procedure, graded correct] ~a\n\n" id procedure-text) off) '("p"))))

(test-exit)
