;; test-graph-describe.ss
;; A node whose body is over graph-description-limit characters gets a description written by the
;; agent's own model, in up to two extra calls at the end of each user turn. A
;; node whose call fails keeps its stand-in and is listed again next
;; turn. No Ollama required: embed-server.py fakes /v1/messages and
;; answers from a script the test posts. Needs python3.

(import (chezscheme)
        (scheme-agent agent-loop)
        (scheme-agent graph-store)
        (scheme-agent graph-describe)
        (scheme-agent graph-record)
        (scheme-agent llm-client)
        (scheme-agent tool-registry)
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

(define (to-json-string obj)
  (call-with-string-output-port (lambda (p) (json-write obj p))))

(define base (start-server))

(define (script! replies)
  (http-post (string-append base "/script") '() replies))

;; One scripted reply holding text.
(define (text-reply text)
  (vector (cons "content" (list (vector (cons "type" "text") (cons "text" text))))
          (cons "stop_reason" "end_turn")))

(define (script-texts! . texts)
  (script! (to-json-string (map text-reply texts))))

;; The body of the last /v1/messages request.
(define (last-request)
  (json-read (open-string-input-port (cdr (http-get (string-append base "/last") '())))))

(define (last-prompt)
  (json-ref (car (json-ref (last-request) "messages" '())) "content" ""))

;; Marks the next request so a test can tell whether a call was made.
(define (mark!)
  (llm-chat (make-llm-client "fake" base "dummy" 0)
            (list (make-message "user" "MARK"))))

(define (long-body tag n)
  (let ((s (make-string n #\x)))
    (string-append tag " " (substring s 0 (- n (string-length tag) 1)))))

;; Adds one tool_result per body, in order. A loop, not map: Chez applies
;; map's procedure in no fixed order.
(define (add-all! g bodies)
  (let loop ((bodies bodies) (acc '()))
    (if (null? bodies)
        (reverse acc)
        (loop (cdr bodies) (cons (graph-store-add-node! g "tool_result" (car bodies)) acc)))))

(define (string-search hay needle)
  (let ((n (string-length needle)))
    (let loop ((i 0))
      (cond ((> (+ i n) (string-length hay)) #f)
            ((string=? (substring hay i (+ i n)) needle) i)
            (else (loop (+ i 1)))))))

(define (listed? id) (and (string-contains (last-prompt) (format "[~a]" id)) #t))

(define (desc g id) (graph-node-description (graph-store-get g id)))
(define (pending? g id) (graph-node-pending? (graph-store-get g id)))

(define path "/tmp/scheme-agent-graph-describe-test.db")
(define client (make-llm-client "fake" base "dummy" 0))

(display "=== scheme-agent graph description tests ===\n\n")

;; ---------------------------------------------------------------------------
(display "Test 1: nothing pending means no call\n")
(remove-db path)
(let ((g (make-graph-store path)))
  (graph-store-add-node! g "input" "short")
  (mark!)
  (assert-equal "nothing described" (graph-describe-pending! g client) 0)
  (assert-equal "no request was sent" (last-prompt) "MARK"))

;; ---------------------------------------------------------------------------
(display "\nTest 2: one call describes every long node, and only those\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (s (graph-store-add-node! g "input" "short one"))
       (a (graph-store-add-node! g "tool_result" (long-body "alpha" 1500)))
       (b (graph-store-add-node! g "tool_result" (long-body "beta" 1001))))
  (script-texts! (to-json-string
                  (vector (cons (number->string a) "Alpha config dump, port 6543.")
                          (cons (number->string b) "Beta log tail, two errors."))))
  (assert-equal "two described" (graph-describe-pending! g client) 2)
  (assert-equal "a's description" (desc g a) "Alpha config dump, port 6543.")
  (assert-equal "b's description" (desc g b) "Beta log tail, two errors.")
  (assert-true "a no longer pending" (not (pending? g a)))
  (assert-true "b no longer pending" (not (pending? g b)))
  (assert-equal "nothing left pending" (graph-store-pending g) '())
  (assert-equal "search finds the generated words" (map car (graph-store-search g "6543" 5)) (list a))
  (let ((p (last-prompt)) (req (last-request)))
    (assert-true "the prompt names a" (string-contains p (string-append "[" (number->string a) "]")))
    (assert-true "the prompt names b" (string-contains p (string-append "[" (number->string b) "]")))
    (assert-true "the prompt omits the short node"
                 (not (string-contains p (string-append "[" (number->string s) "]"))))
    (assert-true "the prompt carries a's body" (string-contains p (long-body "alpha" 1500)))
    (assert-true "the prompt names the node's kind" (string-contains p "tool_result"))
    (assert-true "a system prompt is sent" (string? (json-ref req "system" #f)))
    (assert-true "the system prompt states the limit"
                 (string-contains (json-ref req "system" "") (number->string graph-description-limit)))
    (assert-equal "no tools are offered" (json-ref req "tools" #f) #f)
    (assert-equal "room for ten full descriptions" (json-ref req "max_tokens" #f) 8192)
    (assert-true "the system prompt shows the reply's shape"
                 (string-contains (json-ref req "system" "") "{\"12\": \"...\"}"))))

(display "\nTest 2a: a long line the user typed is an input to the describer, recorded either way\n")
(let* ((g (make-graph-store ":memory:"))
       (a (graph-store-add-node! g "input" (long-body "alpha" 1001)))
       (b (graph-store-add-node! g "tool_result" (long-body "beta" 1001) #f "ask_user"))
       (c (graph-store-add-node! g "tool_result" (long-body "gamma" 1001) #f "read_file")))
  (script-texts! "{\"1\": \"a\", \"2\": \"b\", \"3\": \"c\"}")
  (graph-describe-pending! g client)
  (assert-true "an input" (string-contains (last-prompt) "[1] input\nalpha"))
  (assert-true "an ask_user result" (string-contains (last-prompt) "[2] input\nbeta"))
  (assert-true "another tool's result" (string-contains (last-prompt) "[3] tool_result\ngamma")))

(display "\nTest 2c: with group segmentation a long step gets its related edges once described\n")
(parameterize ((graph-segment-group? #t))
  (let* ((g (make-graph-store ":memory:"))
         (a (graph-store-add-node! g "note" "staging database db1 dump log"))
         (b (graph-record-input! g (long-body "alpha" 1001)))
         (c (graph-store-add-node! g "tool_result" (long-body "gamma" 1001) #f "read_file")))
    (assert-equal "none before" (graph-store-edge-weight g b a "related") #f)
    (script-texts! "{\"2\": \"dump of the staging database, with its log\", \"3\": \"staging database log\"}")
    (assert-equal "both described" (graph-describe-pending! g client) 2)
    (assert-true "a user line joins the note" (graph-store-edge-weight g b a "related"))
    (assert-true "a result joins the note" (graph-store-edge-weight g c a "related"))
    (assert-true "and the step described before it" (graph-store-edge-weight g c b "related"))))

(display "\nTest 2b: the limits on a turn's describe calls\n")
(assert-equal "ten nodes per call" graph-describe-batch-limit 10)
(assert-equal "40000 body characters per call" graph-describe-call-limit 40000)
(assert-equal "two calls per turn" graph-describe-calls-per-turn 2)
(assert-equal "the call gives up after 120 seconds" (graph-describe-timeout) 120)
(assert-equal "bodies cut at 20000 characters" graph-describe-body-limit 20000)

;; ---------------------------------------------------------------------------
(display "\nTest 3: a fenced reply with prose around it is read\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (a (graph-store-add-node! g "tool_result" (long-body "alpha" 1200))))
  (script-texts! (string-append "Here you go:\n```json\n{\"" (number->string a)
                                "\": \"Fenced {braces} inside.\"}\n```\nDone."))
  (assert-equal "one described" (graph-describe-pending! g client) 1)
  (assert-equal "description" (desc g a) "Fenced {braces} inside."))

;; ---------------------------------------------------------------------------
(display "\nTest 3b: one character after the object\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (a (graph-store-add-node! g "tool_result" (long-body "alpha" 1200))))
  (script-texts! (string-append "{\"" (number->string a) "\": \"Dot after.\"}."))
  (assert-equal "one described" (graph-describe-pending! g client) 1)
  (assert-equal "description" (desc g a) "Dot after."))

(display "\nTest 4: over-long, blank, unknown and non-string answers\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (s (graph-store-add-node! g "input" "short one"))
       (a (graph-store-add-node! g "tool_result" (long-body "alpha" 1200)))
       (b (graph-store-add-node! g "tool_result" (long-body "beta" 1200)))
       (c (graph-store-add-node! g "tool_result" (long-body "gamma" 1200)))
       (d (graph-store-add-node! g "tool_result" (long-body "delta" 1200)))
       (e (graph-store-add-node! g "tool_result" (long-body "epsilon" 1200)))
       (stand-in-b (desc g b))
       (stand-in-c (desc g c)))
  (script-texts! (to-json-string
                  (vector (cons (number->string a) (make-string 1500 #\d))
                          (cons (number->string b) "   ")
                          (cons (number->string c) 42)
                          (cons (number->string d) "Z")
                          (cons (number->string e) (make-string graph-description-limit #\e))
                          (cons (number->string s) "hijacked")
                          (cons "999" "no such node"))))
  (assert-equal "a, d and e are described" (graph-describe-pending! g client) 3)
  (assert-equal "a one-character description is kept" (desc g d) "Z")
  (assert-equal "a description of exactly the limit is kept whole"
                (desc g e) (make-string graph-description-limit #\e))
  (assert-equal "an over-long description is cut to the limit"
                (desc g a) (make-string graph-description-limit #\d))
  (assert-true "a blank answer leaves b pending" (pending? g b))
  (assert-equal "b keeps its stand-in" (desc g b) stand-in-b)
  (assert-true "a non-string answer leaves c pending" (pending? g c))
  (assert-equal "c keeps its stand-in" (desc g c) stand-in-c)
  (assert-equal "a node not asked about is untouched" (desc g s) "short one")
  (assert-equal "b and c are pending" (graph-store-pending g) (list b c)))

;; ---------------------------------------------------------------------------
(display "\nTest 4b: an answer that is blank once cut leaves the node pending, and raises nothing\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (a (graph-store-add-node! g "tool_result" (long-body "alpha" 1200))))
  (script-texts! (to-json-string
                  (vector (cons (number->string a)
                                (string-append (make-string graph-description-limit #\space)
                                               "real words")))))
  (assert-equal "nothing described" (graph-describe-pending! g client) 0)
  (assert-true "a stays pending" (pending? g a)))

(display "\nTest 5: a failed call keeps the stand-ins, and the next call retries them\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (a (graph-store-add-node! g "tool_result" (long-body "alpha" 1200)))
       (stand-in (desc g a)))
  (script-texts! "I cannot do that." "[1, 2]")
  (assert-equal "garbage describes nothing" (graph-describe-pending! g client) 0)
  (assert-true "a stays pending" (pending? g a))
  (assert-equal "a keeps its stand-in" (desc g a) stand-in)
  (assert-equal "a JSON array describes nothing" (graph-describe-pending! g client) 0)
  (assert-true "a still pending" (pending? g a))
  (script-texts! (to-json-string (vector (cons (number->string a) "Alpha, second try."))))
  (assert-equal "the retry describes it" (graph-describe-pending! g client) 1)
  (assert-equal "description" (desc g a) "Alpha, second try.")
  (assert-true "the retry listed a again"
               (string-contains (last-prompt) (string-append "[" (number->string a) "]"))))

(display "\nTest 6: an unreachable model raises nothing\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (a (graph-store-add-node! g "tool_result" (long-body "alpha" 1200)))
       (dead (make-llm-client "fake" "http://127.0.0.1:9" "dummy" 0)))
  (assert-equal "nothing described" (graph-describe-pending! g dead) 0)
  (assert-true "a stays pending" (pending? g a)))

;; ---------------------------------------------------------------------------
(display "\nTest 7: one call lists at most the batch limit, oldest first, bodies capped\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (n (+ graph-describe-batch-limit 2))
       (ids (let loop ((i 0) (acc '()))
              (if (= i n)
                  (reverse acc)
                  (loop (+ i 1)
                        (cons (graph-store-add-node! g "tool_result"
                                (long-body (string-append "node" (number->string i))
                                           (if (= i 0) (+ graph-describe-body-limit 500) 1200)))
                              acc))))))
  (script-texts! "{}")
  (graph-describe-pending! g client)
  (let ((p (last-prompt)))
    (for-each (lambda (id k)
                (assert-equal (format "node ~a listed? ~a" k (< k graph-describe-batch-limit))
                              (and (string-contains p (string-append "[" (number->string id) "]")) #t)
                              (< k graph-describe-batch-limit)))
              ids (iota n))
    (assert-true "the huge body is cut"
                 (not (string-contains p (make-string (+ graph-describe-body-limit 1) #\x))))
    (assert-true "the cut is marked" (string-contains p "[truncated]"))
    (assert-true "the cut keeps the body's first limit characters, then the mark"
                 (string-contains p (string-append "tool_result\n"
                                                   (substring (graph-node-body (graph-store-get g (car ids)))
                                                              0 graph-describe-body-limit)
                                                   "\n[truncated]\n"))))
  (assert-equal "all still pending" (length (graph-store-pending g)) n))

;; ---------------------------------------------------------------------------
(define long-output (long-body "port=6543" 1500))
(define tools
  (list (make-tool "dump" "dump config" (vector (cons "type" "object"))
                   (lambda (input) long-output))
        (make-tool "peek" "short output" (vector (cons "type" "object"))
                   (lambda (input) "tiny"))))

(define (tool-turn name)
  (vector (cons "content" (list (vector (cons "type" "tool_use") (cons "id" "t1")
                                        (cons "name" name) (cons "input" (vector)))))
          (cons "stop_reason" "tool_use")))

(define (result-id g)
  (car (filter (lambda (id) (string=? "tool_result" (graph-node-kind (graph-store-get g id))))
               (graph-store-newest g 10))))

(display "\nTest 7c: one call sends at most the call limit of body characters\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (third (quotient graph-describe-call-limit 3))
       ;; Two bodies a little over a third each fit; a third would not.
       (ids (add-all! g (list (long-body "one" (+ third 100)) (long-body "two" (+ third 100))
                              (long-body "three" (+ third 100))))))
  (script-texts! "{}")
  (graph-describe-pending! g client)
  (let ((p (last-prompt)))
    (assert-true "the first is listed" (string-contains p (format "[~a]" (car ids))))
    (assert-true "the second is listed" (string-contains p (format "[~a]" (cadr ids))))
    (assert-true "the third waits" (not (string-contains p (format "[~a]" (caddr ids)))))))
(remove-db path)
(let* ((g (make-graph-store path))
       (half (quotient graph-describe-call-limit 2))
       ;; Two bodies that fill the call limit exactly, neither cut.
       (ids (add-all! g (list (long-body "left" half) (long-body "right" half)))))
  (script-texts! "{}")
  (graph-describe-pending! g client)
  (let ((p (last-prompt)))
    (assert-true "bodies that fill the limit exactly both go"
                 (and (string-contains p (format "[~a]" (car ids)))
                      (string-contains p (format "[~a]" (cadr ids)))
                      #t))))

(display "\nTest 7d: a model slower than the timeout describes nothing and raises nothing\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (a (graph-store-add-node! g "tool_result" (long-body "alpha" 1200)))
       (t0 (time-second (current-time))))
  (script! (to-json-string
            (list (vector (cons "_delay" 4)
                          (cons "content" (list (vector (cons "type" "text")
                                                        (cons "text" (format "{\"~a\": \"late\"}" a)))))
                          (cons "stop_reason" "end_turn")))))
  (assert-equal "nothing described"
                (parameterize ((graph-describe-timeout 1)) (graph-describe-pending! g client)) 0)
  (assert-true "it gave up before the reply came" (< (- (time-second (current-time)) t0) 4))
  (assert-true "a stays pending" (pending? g a)))

(display "\nTest 7e: after a failed call, newer nodes go first and the batch halves\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (n (+ graph-describe-batch-limit 2))
       (ids (add-all! g (map (lambda (k) (long-body (format "n~a" k) 1200)) (iota n))))
       (old (list-head ids graph-describe-batch-limit))
       (new (list-tail ids graph-describe-batch-limit)))
  (script-texts! "no json" "no json" "no json" "{}" "{}")
  (assert-equal "the first call fails" (graph-describe-pending! g client) 0)
  (assert-true "it listed the oldest batch" (for-all listed? old))
  (graph-describe-pending! g client)
  (assert-true "the next call lists the two newer nodes" (for-all listed? new))
  (assert-equal "and half a batch in all"
                (length (filter listed? ids)) (quotient graph-describe-batch-limit 2))
  (assert-true "the newer nodes come before the failed ones"
               (< (string-search (last-prompt) (format "[~a]" (car new)))
                  (string-search (last-prompt) (format "[~a]" (car old)))))
  (graph-describe-pending! g client)
  (assert-equal "the third call quarters it"
                (length (filter listed? ids)) (quotient graph-describe-batch-limit 4))
  (assert-true "and takes the nodes that failed longest ago"
               (and (listed? (list-ref old 3)) (listed? (list-ref old 4))))
  (graph-describe-pending! g client)
  (assert-equal "the third failure leaves one node" (length (filter listed? ids)) 1)
  (graph-describe-pending! g client)
  (assert-equal "a call that answers resets the next batch to full"
                (length (filter listed? ids)) graph-describe-batch-limit)
  (assert-true "never below one node"
               (begin (script-texts! "x" "x" "x" "x" "x" "x")
                      (for-each (lambda (k) (graph-describe-pending! g client)) (iota 6))
                      (= 1 (length (filter listed? ids))))))
(remove-db path)
(let* ((g (make-graph-store path))
       (ids (add-all! g (list (long-body "stuck" 1200)))))
  (script-texts! "garbage" "garbage" "garbage" "garbage" "garbage")
  (for-each (lambda (k) (graph-describe-pending! g client)) (iota 5))
  (assert-true "a lone failing node is still listed after repeated failures" (listed? (car ids))))
(remove-db path)
(let* ((g (make-graph-store path))
       (ids (add-all! g (list (long-body "blank" 1200) (long-body "fine" 1200)))))
  (script-texts! (to-json-string (vector (cons (number->string (car ids)) "  "))))
  (graph-describe-pending! g client)
  (let ((late (graph-store-add-node! g "tool_result" (long-body "late" 1200))))
    (script-texts! "{}")
    (graph-describe-pending! g client)
    (let ((p (last-prompt)))
      (assert-true "an answered call puts the unanswered nodes behind a newer one"
                   (< (string-search p (format "[~a]" late))
                      (string-search p (format "[~a]" (car ids))))))))

;; ---------------------------------------------------------------------------
;; One call per turn fell 74 nodes behind in a 54-turn run, so
;; search never saw a description of anything recent.

;; A reply that describes each id in ids, as "about <id>".
(define (describes ids)
  (to-json-string (list->vector (map (lambda (id) (cons (number->string id) (format "about ~a" id)))
                                     ids))))

(define (sublist l start n) (list-head (list-tail l start) n))

(display "\nTest 7f: one turn's pass calls again until the pending nodes are described\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (n graph-describe-batch-limit)
       (ids (add-all! g (map (lambda (k) (long-body (format "n~a" k) 1200)) (iota (+ n 2))))))
  (script-texts! (describes (list-head ids n)) (describes (list-tail ids n)) "{}")
  (assert-equal "both batches are described" (graph-describe-pending! g client) (+ n 2))
  (assert-equal "nothing is left pending" (graph-store-pending g) '())
  (assert-equal "the second call lists only the second batch"
                (filter listed? ids) (list-tail ids n))
  (assert-equal "the last node's description" (desc g (list-ref ids (+ n 1)))
                (format "about ~a" (list-ref ids (+ n 1)))))

(display "\nTest 7g: a pass stops at the calls-per-turn limit\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (n graph-describe-batch-limit)
       (most (* n graph-describe-calls-per-turn))
       (ids (add-all! g (map (lambda (k) (long-body (format "n~a" k) 1200)) (iota (+ most 1))))))
  (apply script-texts!
         (map (lambda (k) (describes (if (< k graph-describe-calls-per-turn)
                                         (sublist ids (* k n) n)
                                         (list-tail ids most))))
              (iota (+ graph-describe-calls-per-turn 1))))
  (assert-equal "the limit's worth is described" (graph-describe-pending! g client) most)
  (assert-equal "the rest waits for the next turn" (graph-store-pending g) (list-tail ids most))
  (assert-equal "the next turn describes it" (graph-describe-pending! g client) 1))

(display "\nTest 7h: a pass stops at a failed call, and does not retry a failed node\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (n graph-describe-batch-limit)
       (ids (add-all! g (map (lambda (k) (long-body (format "n~a" k) 1200)) (iota (* 3 n))))))
  (script-texts! "no json" (describes (sublist ids n n)))
  (assert-equal "nothing is described" (graph-describe-pending! g client) 0)
  (assert-equal "no call follows the failed one" (filter listed? ids) (list-head ids n)))
(remove-db path)
(let* ((g (make-graph-store path))
       (ids (add-all! g (list (long-body "blank" 1200) (long-body "fine" 1200)))))
  (script-texts! (describes (cdr ids)) (describes ids))
  (assert-equal "the answered node is described" (graph-describe-pending! g client) 1)
  (assert-equal "the unanswered one waits for the next turn" (graph-store-pending g)
                (list (car ids))))

(display "\nTest 7h2: a call that describes a single node is followed by another\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (old (graph-store-add-node! g "tool_result" (long-body "old" 1200))))
  ;; Three failed calls halve the batch from ten to one.
  (script-texts! "x" "x" "x")
  (for-each (lambda (k) (graph-describe-pending! g client)) (iota 3))
  (let ((ids (add-all! g (list (long-body "one" 1200) (long-body "two" 1200)))))
    (script-texts! (describes (list-head ids 1)) (describes (cdr ids)))
    (assert-equal "both new nodes are described" (graph-describe-pending! g client) 2)
    (assert-equal "the old one still waits" (graph-store-pending g) (list old))))

(display "\nTest 7i: two bodies over the cut size fill one call\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (big (+ graph-describe-body-limit 500))
       (ids (add-all! g (list (long-body "left" big) (long-body "right" big)
                              (long-body "next" 1200)))))
  (script-texts! "{}")
  (graph-describe-pending! g client)
  (assert-equal "both are listed and the next waits" (filter listed? ids) (list-head ids 2)))

(display "\nTest 7b: a body of exactly the cut size is sent whole\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (a (graph-store-add-node! g "tool_result" (long-body "alpha" graph-describe-body-limit))))
  (script-texts! "{}")
  (graph-describe-pending! g client)
  (assert-true "not marked as cut" (not (string-contains (last-prompt) "[truncated]")))
  (assert-true "the whole body is sent"
               (string-contains (last-prompt) (long-body "alpha" graph-describe-body-limit))))

(display "\nTest 8: agent-run describes the turn's long node after its reply\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (agent (make-agent client "prompt" tools 5 g)))
  ;; The description reply is scripted below, once the id is known: the
  ;; store is fresh, so input 1, call 2, result 3, reply 4.
  (script! (to-json-string (list (tool-turn "dump") (text-reply "It is 6543.")
                                 (text-reply "{\"3\": \"Config dump: port 6543.\"}"))))
  (assert-equal "the turn's text is the reply, not the description call"
                (agent-run agent "which port?") "It is 6543.")
  (let ((r (result-id g)))
    (assert-equal "the result is node 3" r 3)
    (assert-equal "its description is generated" (desc g r) "Config dump: port 6543.")
    (assert-true "no longer pending" (not (pending? g r))))
  (assert-equal "the description call wrote no node" (graph-store-count g) 4)
  (assert-true "the description call listed node 3" (string-contains (last-prompt) "[3]")))

(display "\nTest 9: a turn with no long node makes no extra call\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (agent (make-agent client "prompt" tools 5 g)))
  (script! (to-json-string (list (tool-turn "peek") (text-reply "Tiny."))))
  (assert-equal "reply" (agent-run agent "peek?") "Tiny.")
  (assert-true "the last request was the turn's own"
               (not (string-contains (to-json-string (last-request)) graph-describe-marker))))

(display "\nTest 10: a failed description call leaves the turn intact, and the next turn retries\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (agent (make-agent client "prompt" tools 5 g)))
  (script! (to-json-string (list (tool-turn "dump") (text-reply "It is 6543.")
                                 (text-reply "not json at all"))))
  (assert-equal "reply" (agent-run agent "which port?") "It is 6543.")
  (assert-true "node 3 stays pending" (pending? g 3))
  (script! (to-json-string (list (text-reply "Hello.")
                                 (text-reply "{\"3\": \"Config dump: port 6543.\"}"))))
  (assert-equal "next turn's reply" (agent-run agent "hi") "Hello.")
  (assert-equal "the next turn described node 3" (desc g 3) "Config dump: port 6543."))

(display "\nTest 10b: a description call that raises inside agent-run still returns the turn's reply\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (agent (make-agent client "prompt" tools 5 g)))
  (script! (to-json-string
            (list (tool-turn "dump") (text-reply "It is 6543.")
                  (vector (cons "_delay" 3)
                          (cons "content" (list (vector (cons "type" "text")
                                                        (cons "text" "{\"3\": \"late\"}"))))
                          (cons "stop_reason" "end_turn")))))
  (assert-equal "reply"
                (parameterize ((graph-describe-timeout 1)) (agent-run agent "which port?"))
                "It is 6543.")
  (assert-true "node 3 stays pending" (pending? g 3)))

(display "\nTest 10c: a long reply is described in its own turn\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (agent (make-agent client "prompt" '() 5 g))
       (long-reply (long-body "answer" 1500)))
  ;; input 1, reply 2
  (script! (to-json-string (list (text-reply long-reply)
                                 (text-reply "{\"2\": \"A long answer.\"}"))))
  (assert-equal "reply" (agent-run agent "explain") long-reply)
  (assert-equal "the reply's description is generated" (desc g 2) "A long answer.")
  (assert-true "no longer pending" (not (pending? g 2))))

(display "\nTest 11: a turn cut off by max-iterations still describes its long nodes\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (agent (make-agent client "prompt" tools 1 g)))
  (script! (to-json-string (list (tool-turn "dump")
                                 (text-reply "{\"3\": \"Config dump: port 6543.\"}"))))
  (agent-run agent "which port?")
  (assert-equal "node 3 described" (desc g 3) "Config dump: port 6543."))

(display "\nTest 12: without a graph store no description call is made\n")
(let ((agent (make-agent client "prompt" tools 5 #f)))
  (script! (to-json-string (list (tool-turn "dump") (text-reply "It is 6543."))))
  (assert-equal "reply" (agent-run agent "which port?") "It is 6543.")
  (assert-true "the last request was the turn's own"
               (not (string-contains (to-json-string (last-request)) graph-describe-marker))))

(http-post (string-append base "/shutdown") '() "")
(close-port server-stdin)
(remove-db path)
(test-exit)
