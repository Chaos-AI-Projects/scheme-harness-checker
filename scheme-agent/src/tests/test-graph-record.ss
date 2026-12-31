;; test-graph-record.ss
;; The agent loop records every step in the
;; graph memory as it happens. Inputs, reasoning, tool calls, tool
;; results and replies each become a node, joined by triggered_by,
;; result_of and related edges. No Ollama required: embed-server.py fakes
;; /v1/messages and answers from a script the test posts. Needs python3.

(import (chezscheme)
        (scheme-agent agent-loop)
        (scheme-agent graph-store)
        (scheme-agent graph-record)
        (scheme-agent llm-client)
        (scheme-agent tool-registry)
        (scheme-agent procedures)
        (scheme-agent tools scheme-eval)
        (scheme-agent http)
        (scheme-agent sqlite)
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

(define (script! base replies)
  (http-post (string-append base "/script") '() replies))

(define (kinds g)
  (map (lambda (r) (vector-ref r 0))
       (sqlite-query (graph-store-db g) "SELECT kind FROM node WHERE kind <> 'summary' ORDER BY node_id" '())))

(define (bodies g)
  (map (lambda (r) (vector-ref r 0))
       (sqlite-query (graph-store-db g) "SELECT body FROM node ORDER BY node_id" '())))

;; Edges other than follows and summarises, as (src dst kind), in a fixed order.
(define (edges g)
  (map (lambda (r) (list (vector-ref r 0) (vector-ref r 1) (vector-ref r 2)))
       (sqlite-query (graph-store-db g)
         "SELECT src, dst, kind FROM edge WHERE kind NOT IN ('follows', 'summarises') ORDER BY src, dst, kind" '())))

(define (close? a b) (< (abs (- a b)) 1e-9))

(define path "/tmp/scheme-agent-graph-record-test.db")

(display "=== scheme-agent graph recording tests ===\n\n")

;; ---------------------------------------------------------------------------
(display "Test 1: an input is linked to its best earlier inputs, by rank\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (a (graph-store-add-node! g "input" "staging port staging port staging"))
       (r (graph-store-add-node! g "reply" "staging port staging port staging port"))
       (b (graph-store-add-node! g "input" "the staging port"))
       (c (graph-store-add-node! g "input" "staging"))
       (d (graph-store-add-node! g "input" "port number"))
       (e (graph-store-add-node! g "input" "lunch"))
       ;; The ranking the recorder sees: the search runs before the node is written.
       (ranked (map car (graph-store-search g "staging port" 3 "input")))
       (new (graph-record-input! g "staging port")))
  (assert-equal "the input is a node of kind input" (graph-node-kind (graph-store-get g new)) "input")
  (assert-equal "its body is the text" (graph-node-body (graph-store-get g new)) "staging port")
  (let ((related (map cadr (filter (lambda (x) (and (= (car x) new) (string=? (caddr x) "related")))
                                   (edges g)))))
    (assert-equal "the limit is three" graph-related-limit 3)
    (assert-equal "three related edges, though four inputs match" (length related) 3)
    (assert-true "never to a reply" (not (memv r related)))
    (assert-true "never to a non-match" (not (memv e related)))
    (assert-true "never to itself" (not (memv new related))))
  (let ((hits (graph-store-search g "staging port" 3 "input")))
    (assert-equal "k of 0 finds nothing" (graph-store-search g "staging" 0 "input") '())
    (assert-equal "a negative k finds nothing" (graph-store-search g "staging" -1 "input") '())
    (assert-true "search by kind returns only inputs"
                 (for-all (lambda (h) (string=? "input" (graph-node-kind (graph-store-get g (car h)))))
                          hits))
    (begin
      (assert-true "rank 1 weighs 1"
                   (close? 1.0 (graph-store-edge-weight g new (car ranked) "related")))
      (assert-true "rank 2 weighs 1/2"
                   (close? 0.5 (graph-store-edge-weight g new (cadr ranked) "related")))
      (assert-true "rank 3 weighs 1/3"
                   (close? (/ 1.0 3) (graph-store-edge-weight g new (caddr ranked) "related"))))))

(display "\nTest 1b: related edges follow topic words, not phrasing\n")
(let* ((g (make-graph-store ":memory:"))
       (a (graph-record-input! g "I'm looking for help with the tulips, please"))
       (b (graph-record-input! g "I'm looking for help with the invoices, please"))
       (c (graph-record-input! g "what about the tulips?"))
       (d (graph-record-input! g "what is it for?")))
  (assert-equal "shared phrasing makes no edge" (graph-store-edge-weight g b a "related") #f)
  (assert-true "a shared topic does" (graph-store-edge-weight g c a "related"))
  (assert-equal "and only to its topic" (graph-store-edge-weight g c b "related") #f)
  (assert-equal "an input of function words alone gets none"
                (map (lambda (x) (graph-store-edge-weight g d x "related")) (list a b c))
                '(#f #f #f)))

(display "\nTest 2: a first input, or one with no words, gets no related edge\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (a (graph-record-input! g "hello there"))
       (b (graph-record-input! g "   ")))
  (assert-equal "two nodes" (graph-store-count g) 2)
  (assert-equal "no edges but follows" (edges g) '()))

;; ---------------------------------------------------------------------------
(define base (start-server))

(define tool-use-reply
  (string-append
   "[{\"content\": ["
   "{\"type\": \"thinking\", \"thinking\": \"Need the port.\"},"
   "{\"type\": \"text\", \"text\": \"Checking both.\"},"
   "{\"type\": \"tool_use\", \"id\": \"tu1\", \"name\": \"lookup\", \"input\": {\"key\": \"port\"}},"
   "{\"type\": \"tool_use\", \"id\": \"tu2\", \"name\": \"boom\", \"input\": {}}"
   "], \"stop_reason\": \"tool_use\"},"
   "{\"content\": [{\"type\": \"text\", \"text\": \"It is 6543.\"}], \"stop_reason\": \"end_turn\"}]"))

(define tools
  (list (make-tool "lookup" "look up" (vector (cons "type" "object"))
                   (lambda (input) "port=6543"))
        (make-tool "boom" "fails" (vector (cons "type" "object"))
                   (lambda (input) (error 'boom "no such thing")))))

(display "\nTest 3: agent-run records input, reasoning, calls, results and reply in order\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (client (make-llm-client "fake" base "dummy" 0))
       (agent (make-agent client "prompt" tools 5 g)))
  (script! base tool-use-reply)
  (let ((text (agent-run agent "which port?")))
    (assert-equal "the reply text is returned" text "It is 6543."))
  (assert-equal "node kinds in order" (kinds g)
                '("input" "reasoning" "tool_call" "tool_call" "tool_result" "tool_result" "reply"))
  (let ((b (bodies g)))
    (assert-equal "input body is the user's words" (list-ref b 0) "which port?")
    (assert-equal "reasoning holds thinking then text" (list-ref b 1) "Need the port.\n\nChecking both.")
    (assert-equal "first call names its tool and input" (list-ref b 2) "lookup {\"key\": \"port\"}")
    (assert-equal "second call" (list-ref b 3) "boom {}")
    (assert-equal "first result is the tool output" (list-ref b 4) "port=6543")
    (assert-equal "a failed tool's result is its error" (list-ref b 5) "Error: no such thing")
    (assert-equal "reply body" (list-ref b 6) "It is 6543."))
  (assert-equal "calls and results carry their tool's name, a failed one too"
                (map (lambda (id) (graph-node-source (graph-store-get g id))) '(1 2 3 4 5 6 7))
                '(#f #f "lookup" "boom" "lookup" "boom" #f))
  ;; Ids are 1..7 in a fresh store.
  (assert-equal "edges" (edges g)
                '((3 1 "triggered_by") (3 2 "triggered_by")
                  (4 1 "triggered_by") (4 2 "triggered_by")
                  (5 3 "result_of") (6 4 "result_of")
                  (7 1 "result_of")))
  (assert-equal "follows chain runs through every node"
                (map (lambda (r) (list (vector-ref r 0) (vector-ref r 1)))
                     (sqlite-query (graph-store-db g)
                       "SELECT src, dst FROM edge WHERE kind = 'follows' ORDER BY src" '()))
                '((2 1) (3 2) (4 3) (5 4) (6 5) (7 6))))

(display "\nTest 4: a tool call with no reasoning has one triggered_by edge\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (client (make-llm-client "fake" base "dummy" 0))
       (agent (make-agent client "prompt" tools 5 g)))
  (script! base (string-append
                 "[{\"content\": [{\"type\": \"tool_use\", \"id\": \"t\", \"name\": \"lookup\", \"input\": {}}],"
                 " \"stop_reason\": \"tool_use\"}]"))
  (agent-run agent "port?")
  (assert-equal "no reasoning node" (kinds g) '("input" "tool_call" "tool_result" "reply"))
  (assert-equal "the reply is the server's default" (list-ref (bodies g) 3) "ok")
  (assert-equal "edges" (edges g)
                '((2 1 "triggered_by") (3 2 "result_of") (4 1 "result_of"))))

(display "\nTest 5: agent-run-with-history records the input it is given, not the augmented message\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (client (make-llm-client "fake" base "dummy" 0))
       (agent (make-agent client "prompt" '() 5 g)))
  (script! base "[]")
  (let-values (((text msgs)
                (agent-run-with-history
                 agent (list (make-message "user" "Context block\n\nwhich port?")) "which port?")))
    (assert-equal "text" text "ok")
    (assert-equal "messages grow by the reply" (length msgs) 2))
  (assert-equal "input and reply" (kinds g) '("input" "reply"))
  (assert-equal "input body" (car (bodies g)) "which port?"))

(display "\nTest 6: without an input argument, the last user message is the input\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (client (make-llm-client "fake" base "dummy" 0))
       (agent (make-agent client "prompt" '() 5 g)))
  (script! base "[]")
  (agent-run-with-history agent (list (make-message "user" "hi")))
  (assert-equal "input body" (car (bodies g)) "hi"))

(display "\nTest 7: a turn that runs out of iterations records no reply\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (client (make-llm-client "fake" base "dummy" 0))
       (agent (make-agent client "prompt" tools 1 g)))
  (script! base (string-append
                 "[{\"content\": [{\"type\": \"text\", \"text\": \"Looking.\"},"
                 " {\"type\": \"tool_use\", \"id\": \"t\", \"name\": \"lookup\", \"input\": {}}],"
                 " \"stop_reason\": \"tool_use\"}]"))
  (assert-equal "returns the text so far" (agent-run agent "port?") "Looking.")
  (assert-equal "no reply node" (kinds g) '("input" "reasoning" "tool_call" "tool_result")))

(display "\nTest 8: four calls in one message are written in the model's order\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (client (make-llm-client "fake" base "dummy" 0))
       (agent (make-agent client "prompt" tools 5 g)))
  (script! base (string-append
                 "[{\"content\": ["
                 "{\"type\": \"tool_use\", \"id\": \"a\", \"name\": \"lookup\", \"input\": {\"n\": 1}},"
                 "{\"type\": \"tool_use\", \"id\": \"b\", \"name\": \"lookup\", \"input\": {\"n\": 2}},"
                 "{\"type\": \"tool_use\", \"id\": \"c\", \"name\": \"lookup\", \"input\": {\"n\": 3}},"
                 "{\"type\": \"tool_use\", \"id\": \"d\", \"name\": \"boom\", \"input\": {\"n\": 4}}"
                 "], \"stop_reason\": \"tool_use\"}]"))
  (agent-run agent "port?")
  (assert-equal "calls in order" (list-tail (bodies g) 1)
                '("lookup {\"n\": 1}" "lookup {\"n\": 2}" "lookup {\"n\": 3}" "boom {\"n\": 4}"
                  "port=6543" "port=6543" "port=6543" "Error: no such thing" "ok"))
  (assert-equal "each result joins its own call" (filter (lambda (e) (string=? (caddr e) "result_of")) (edges g))
                '((6 2 "result_of") (7 3 "result_of") (8 4 "result_of") (9 5 "result_of") (10 1 "result_of"))))

(display "\nTest 9: two tool rounds, then an unknown stop reason, end in a reply\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (client (make-llm-client "fake" base "dummy" 0))
       (agent (make-agent client "prompt" tools 5 g)))
  (script! base (string-append
                 "[{\"content\": [{\"type\": \"tool_use\", \"id\": \"x\", \"name\": \"lookup\", \"input\": {}}],"
                 " \"stop_reason\": \"tool_use\"},"
                 " {\"content\": [{\"type\": \"text\", \"text\": \"Again.\"},"
                 " {\"type\": \"tool_use\", \"id\": \"y\", \"name\": \"lookup\", \"input\": {}}],"
                 " \"stop_reason\": \"tool_use\"},"
                 " {\"content\": [{\"type\": \"text\", \"text\": \"Cut.\"}], \"stop_reason\": \"max_tokens\"}]"))
  (assert-equal "returns the last text" (agent-run agent "port?") "Cut.")
  (assert-equal "kinds" (kinds g)
                '("input" "tool_call" "tool_result" "reasoning" "tool_call" "tool_result" "reply"))
  (assert-equal "edges" (edges g)
                '((2 1 "triggered_by") (3 2 "result_of") (5 1 "triggered_by") (5 4 "triggered_by")
                  (6 5 "result_of") (7 1 "result_of"))))

(display "\nTest 9b: one tool round then a reply fits max-iterations 2\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (client (make-llm-client "fake" base "dummy" 0))
       (agent (make-agent client "prompt" tools 2 g)))
  (script! base (string-append
                 "[{\"content\": [{\"type\": \"tool_use\", \"id\": \"x\", \"name\": \"lookup\", \"input\": {}}],"
                 " \"stop_reason\": \"tool_use\"},"
                 " {\"content\": [{\"type\": \"text\", \"text\": \"Done.\"}], \"stop_reason\": \"end_turn\"}]"))
  (assert-equal "the reply is reached" (agent-run agent "port?") "Done.")
  (assert-equal "kinds" (kinds g) '("input" "tool_call" "tool_result" "reply")))

(display "\nTest 9c: a reply with no stop reason ends the turn\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (client (make-llm-client "fake" base "dummy" 0))
       (agent (make-agent client "prompt" tools 5 g)))
  (script! base "[{\"content\": [{\"type\": \"text\", \"text\": \"Plain.\"}], \"stop_reason\": null}]")
  (assert-equal "text returned" (agent-run agent "hi") "Plain.")
  (assert-equal "kinds" (kinds g) '("input" "reply")))

(display "\nTest 10: results recorded directly\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (in (graph-record-input! g "q"))
       (calls (list (cons "k" in))))
  (assert-equal "the new ids are returned, in order"
   (graph-record-results! g calls
    (list (vector (cons "type" "tool_result") (cons "tool_use_id" "k")
                  (cons "content" (list (vector (cons "type" "text") (cons "text" "hi")))))
          (vector (cons "type" "tool_result") (cons "tool_use_id" "gone") (cons "content" "orphan"))))
   '(2 3))
  (assert-equal "non-string content is stored as JSON" (cadr (bodies g))
                "[{\"type\": \"text\", \"text\": \"hi\"}]")
  (assert-equal "an unknown call id is written without an edge" (caddr (bodies g)) "orphan")
  (assert-equal "nor a tool's name" (graph-node-source (graph-store-get g 3)) #f)
  (assert-equal "only the known result has an edge" (edges g) '((2 1 "result_of"))))

(display "\nTest 10b: an error from ask_user is not the user's words\n")
(let* ((g (make-graph-store ":memory:"))
       (call (graph-store-add-node! g "tool_call" "ask_user {}" #f "ask_user")))
  (graph-record-results! g (list (cons "k" call))
    (list (vector (cons "type" "tool_result") (cons "tool_use_id" "k") (cons "content" "yes, do it"))
          (vector (cons "type" "tool_result") (cons "tool_use_id" "k")
                  (cons "content" "Error: tool not found: ask_user") (cons "is_error" #t))))
  (assert-equal "an answer is, an error is a plain result"
                (map (lambda (id) (graph-node-label (graph-store-get g id))) '(2 3)) '("user" "result")))

(display "\nTest 12: with group segmentation a user line is an ask_user result\n")
(assert-equal "off unless set" (graph-segment-group?) #f)
(parameterize ((graph-segment-group? #t))
  (let* ((g (make-graph-store ":memory:"))
         (three (graph-record-input! g "staging port db1"))
         (two (graph-record-input! g "staging port tulips"))
         (line (graph-record-input! g "db1: which staging port?")))
    (assert-true "three shared topic words make a match" (graph-store-edge-weight g line three "related"))
    (assert-equal "two do not" (graph-store-edge-weight g line two "related") #f)))
;; Two make one from here on, so that the texts below can be short.
(graph-related-floor 2)
(parameterize ((graph-segment-group? #t))
  (let* ((g (make-graph-store ":memory:"))
         (old (graph-store-add-node! g "input" "the staging port"))
         (fetched (graph-store-add-node! g "tool_result" "staging port staging port" #f "read_file"))
         (a (graph-record-input! g "staging port?"))
         (b (graph-record-input! g "that staging port again"))
         (node (graph-store-get g a)))
    (assert-equal "kind" (graph-node-kind node) "tool_result")
    (assert-equal "source" (graph-node-source node) "ask_user")
    (assert-equal "body" (graph-node-body node) "staging port?")
    (assert-equal "shown as the user's" (graph-node-label node) "user")
    (assert-true "related to an older input" (graph-store-edge-weight g a old "related"))
    (assert-true "to an earlier user line" (graph-store-edge-weight g b a "related"))
    (assert-true "and to another tool's result" (graph-store-edge-weight g a fetched "related"))))
(let* ((g (make-graph-store ":memory:"))
       (a (graph-store-add-node! g "tool_result" "staging port" #f "ask_user"))
       (b (graph-record-input! g "staging port?")))
  (assert-equal "without it, an input" (graph-node-kind (graph-store-get g b)) "input")
  (assert-equal "which still finds a user line" (graph-store-edge-weight g b a "related") 1.0))

(define two-rounds
  (string-append
   "[{\"content\": [{\"type\": \"text\", \"text\": \"Both.\"},"
   " {\"type\": \"tool_use\", \"id\": \"x\", \"name\": \"lookup\", \"input\": {}},"
   " {\"type\": \"tool_use\", \"id\": \"y\", \"name\": \"boom\", \"input\": {}}], \"stop_reason\": \"tool_use\"},"
   " {\"content\": [{\"type\": \"text\", \"text\": \"Again.\"},"
   " {\"type\": \"tool_use\", \"id\": \"z\", \"name\": \"lookup\", \"input\": {}}], \"stop_reason\": \"tool_use\"},"
   " {\"content\": [{\"type\": \"text\", \"text\": \"Done.\"}], \"stop_reason\": \"end_turn\"}]"))

(display "\nTest 13: with group segmentation each step points at the results just received\n")
(parameterize ((graph-segment-group? #t))
  (let* ((g (make-graph-store ":memory:"))
         (agent (make-agent (make-llm-client "fake" base "dummy" 0) "prompt" tools 5 g)))
    (script! base two-rounds)
    (assert-equal "the reply" (agent-run agent "port?") "Done.")
    (assert-equal "kinds" (kinds g)
                  '("tool_result" "reasoning" "tool_call" "tool_call" "tool_result" "tool_result"
                    "reasoning" "tool_call" "tool_result" "reply"))
    (assert-equal "edges" (edges g)
                  '((2 1 "triggered_by")
                    (3 1 "triggered_by") (3 2 "triggered_by") (4 1 "triggered_by") (4 2 "triggered_by")
                    (5 3 "result_of") (6 4 "result_of")
                    (7 5 "triggered_by") (7 6 "triggered_by")
                    (8 5 "triggered_by") (8 6 "triggered_by") (8 7 "triggered_by")
                    (9 5 "related") (9 8 "result_of")
                    (10 1 "result_of") (10 9 "triggered_by")))))

(display "\nTest 14: with group segmentation a direct reply joins its user line both ways\n")
(parameterize ((graph-segment-group? #t))
  (let* ((g (make-graph-store ":memory:"))
         (seen (graph-store-add-node! g "note" "seen"))
         (agent (make-agent (make-llm-client "fake" base "dummy" 0) "prompt" tools 5 g)))
    (script! base "[]")
    (agent-run-with-history agent (list (make-message "user" "hi")) "hi" (list seen))
    (assert-equal "edges" (edges g)
                  '((2 1 "recalled") (3 2 "result_of") (3 2 "triggered_by")))))

(display "\nTest 15: a message that asks for tools but names none leaves the received results as they were\n")
(parameterize ((graph-segment-group? #t))
  (let* ((g (make-graph-store ":memory:"))
         (agent (make-agent (make-llm-client "fake" base "dummy" 0) "prompt" tools 5 g)))
    (script! base "[{\"content\": [{\"type\": \"text\", \"text\": \"Hm.\"}], \"stop_reason\": \"tool_use\"}]")
    (agent-run agent "hi")
    (assert-equal "edges" (edges g)
                  '((2 1 "triggered_by") (3 1 "result_of") (3 1 "triggered_by")))))

;; Ids id has related edges to, strongest first.
(define (related g id)
  (map (lambda (r) (vector-ref r 0))
       (sqlite-query (graph-store-db g)
         "SELECT dst FROM edge WHERE src = ? AND kind = 'related' ORDER BY weight DESC" (list id))))

;; Records one result of a call to tool and returns its id.
(define (result! g tool text)
  (let ((call (graph-store-add-node! g "tool_call" (string-append tool " {}") #f tool)))
    (car (graph-record-results! g (list (cons "k" call))
           (list (vector (cons "type" "tool_result") (cons "tool_use_id" "k") (cons "content" text)))))))

(display "\nTest 16: with group segmentation a result is related to earlier results and notes\n")
(parameterize ((graph-segment-group? #t))
  (let* ((g (make-graph-store ":memory:"))
         (note (graph-store-add-node! g "note" "staging database lives on host db1"))
         (reply (graph-store-add-node! g "reply" "staging database host db1"))
         (one (graph-store-add-node! g "note" "staging staging staging"))
         (r (result! g "read_file" "{\"Staging\":{\"database\":\"db1\"}}")))
    (assert-equal "only the note that shares two words, whatever joins them" (related g r) (list note))
    (assert-equal "best match weighs 1" (graph-store-edge-weight g r note "related") 1.0)
    (assert-equal "nor does a repeated word count twice"
                  (related g (result! g "read_file" "staging, staging and staging")) '())
    (parameterize ((graph-related-floor 1))
      (assert-true "a floor of one takes the one-word match" (memv one (related g (result! g "ls" "staging")))))
    (parameterize ((graph-related-floor 4))
      (assert-equal "a floor of four refuses three words" (related g (result! g "ls" "staging database db1")) '())))
  (let* ((g (make-graph-store ":memory:"))
         ;; Four short descriptions rank above the match and fail the floor.
         (_ (let loop ((i 0)) (when (< i 4) (graph-store-add-node! g "note" "tulip") (loop (+ i 1)))))
         (far (graph-store-add-node! g "note" "a long account of the garden where one tulip met one invoice late in spring"))
         (r (result! g "read_file" "tulip invoice")))
    (assert-equal "the floor applies before the limit" (related g r) (list far)))
  (let* ((g (make-graph-store ":memory:"))
         (_ (let loop ((i 0)) (when (< i 4) (graph-store-add-node! g "note" "tulip invoice") (loop (+ i 1)))))
         (r (result! g "read_file" "tulip invoice")))
    (assert-equal "three at most, weighted by rank"
                  (map (lambda (id) (graph-store-edge-weight g r id "related")) '(1 2 3 4))
                  (list 1.0 0.5 (/ 1.0 3) #f))))
(let* ((g (make-graph-store ":memory:"))
       (note (graph-store-add-node! g "note" "staging database")))
  (assert-equal "without it, a result gets none" (related g (result! g "ls" "staging database")) '()))

(display "\nTest 17: what graph-relate! leaves alone\n")
(parameterize ((graph-segment-group? #t))
  (let* ((g (make-graph-store ":memory:"))
         (old (graph-store-add-node! g "note" "staging database db1"))
         (new (graph-store-add-node! g "note" "staging database db2"))
         (call (graph-store-add-node! g "tool_call" "ls staging database" #f "ls"))
         (long (graph-record-input! g (string-append "staging database " (make-string 1000 #\x))))
         (later (graph-store-add-node! g "note" "staging database db3")))
    (graph-relate! g call)
    (assert-equal "a step that is no result or note" (related g call) '())
    (assert-equal "a long step waits for its description" (related g long) '())
    (graph-store-set-description! g long "staging database dump")
    (graph-store-add-edge! g new old "revises" 1.0)
    (graph-relate! g long)
    (assert-equal "then it joins earlier steps only, and no revised note" (related g long) (list new)))
  (let* ((g (make-graph-store ":memory:"))
         (old (graph-store-add-node! g "input" (string-append "staging database " (make-string 1000 #\x))))
         (a (graph-store-add-node! g "note" "staging database"))
         (b (graph-store-add-node! g "input" (string-append "staging database " (make-string 1000 #\y)))))
    (graph-store-set-description! g b "staging database dump")
    (graph-relate! g b)
    (assert-equal "an input recorded before the flag was on" (related g b) '())
    (assert-equal "though later steps join it" (related g (result! g "ls" "dump of the staging database")) (list b a old))))

(display "\nTest 18: only the content of a result is its topic, not the form a tool gives it\n")
(define (eval-scheme code)
  ((tool-handler (scheme-eval-tool)) (vector (cons "code" code))))
(define (page body)
  (call-with-string-output-port
    (lambda (p) (json-write (vector (cons "status" 200) (cons "body" body)) p))))
;; Whether the second of two results of tool is joined to the first.
(define (joined? tool one two)
  (let* ((g (make-graph-store ":memory:"))
         (a (result! g tool one)))
    (pair? (related g (result! g tool two)))))
(define (joined-programs? one two) (joined? "execute_scheme_code" (eval-scheme one) (eval-scheme two)))
(parameterize ((graph-segment-group? #t))
  ;; At a floor of one, a single word of the form would join these.
  (parameterize ((graph-related-floor 1))
    (assert-equal "two programs" (joined-programs? "(+ 40 2)" "(* 7 1.5)") #f)
    (assert-equal "two that raise" (joined-programs? "(/ 1 0)" "(vector-ref (vector) 9)") #f)
    (assert-equal "two that print" (joined-programs? "(display 'tulips)" "(display 'invoices)") #f)
    (assert-equal "two refused, even on one topic"
                  (joined-programs? "(system \"stop staging\")" "(system \"start staging\")") #f)
    (assert-equal "two refused for a name" (joined-programs? "(system \"ls\")" "(delete-file \"tulip\")") #f)
    (assert-equal "two refused for a type" (joined-programs? "(car '())" "(string-length 7)") #f)
    (assert-equal "two pages" (joined? "rest_api_call" (page "sunny\r\n\r\nin Oslo\r\n") (page "invoice\r\n\r\npaid\r\n")) #f)
    (assert-equal "two errors" (joined? "ls" "Error: no such file: a.txt" "Error: no such file: b.txt") #f))
  (assert-equal "two programs that return one topic" (joined-programs? "'(staging port)" "'(port of staging)") #t)
  (assert-equal "two that print one" (joined-programs? "(display 'staging-port)" "(display 'port-staging)") #t)
  (assert-equal "two pages on one topic" (joined? "rest_api_call" (page "invoice\npaid") (page "paid the\ninvoice")) #t)
  ;; Every shared word opens a line, so a search over the raw JSON finds none.
  (assert-equal "two pages of lines" (joined? "rest_api_call" (page "hosts\ndb1\ndb2\ndb3\n") (page "db1\ndb2\ndb3\n")) #t)
  (let ((run "(for-each (lambda (w) (newline) (display w)) '(staging billing payroll))"))
    (assert-equal "one program run twice" (joined-programs? run run) #t))
  (let* ((g (make-graph-store ":memory:"))
         (config "# config\nstaging: 6543\nbilling: 7001\n")
         (file (result! g "read_file" config))
         (short (result! g "rest_api_call" (page config)))
         (long (result! g "rest_api_call" (page (string-append config (make-string 1000 #\space))))))
    (assert-equal "a user line joins a page as it does a file, even one that waits for its description"
                  (parameterize ((graph-related-floor 2))
                    (sort < (related g (graph-record-input! g "restart staging and billing"))))
                  (list file short long)))
  (assert-equal "a page that came as something else is read whole"
                (joined? "rest_api_call" "staging port" "42 staging port") #t)
  (assert-equal "the user's words are read whole, even about an error"
                (let ((g (make-graph-store ":memory:")))
                  (graph-record-input! g "Error: staging port refused")
                  (related g (graph-record-input! g "Error: staging port again"))) '(1))
  (let ((g (make-graph-store ":memory:")))
    ;; Adds a note as memory_note words it, and returns what it is joined to.
    (define (note! text)
      (let ((id (graph-store-add-node! g "note" text)))
        (graph-relate! g id)
        (related g id)))
    (note! "tulips bloom\n\nSource: https://garden.com/a")
    (assert-equal "two notes from two pages" (note! "invoices sent\n\nSource: https://bank.com/b") '())
    (assert-equal "two on one topic" (note! "tulips in bloom\n\nSource: user") '(1))
    (assert-equal "a source inside a note is part of it"
                  (sort < (note! "Source: https://garden.com\n\nwhere tulips bloom early")) '(1 3))
    (assert-equal "an empty note" (note! "") '())))

(display "\nTest 19: a description the model wrote is read whole\n")
(parameterize ((graph-segment-group? #t))
  (let* ((g (make-graph-store ":memory:"))
         (a (graph-store-add-node! g "note" "staging port"))
         (b (result! g "memory_search" (make-string 1001 #\x))))
    (graph-store-set-description! g b "Error: a search for the staging port")
    (graph-relate! g b)
    (assert-equal "joined by its description" (related g b) (list a))))

(display "\nTest 20: with --segment group each step is placed in a group as it is recorded\n")
(define (group-at g id) (graph-store-group g id))
(define (call! g received tool)
  (let ((calls (graph-record-calls! g received
                 (list (vector (cons "type" "text") (cons "text" "thinking of it")))
                 (list (vector (cons "type" "tool_use") (cons "id" "t1") (cons "name" tool) (cons "input" (vector)))))))
    calls))
(define (answer! g calls text)
  (graph-record-results! g calls (list (vector (cons "tool_use_id" "t1") (cons "content" text)))))
(parameterize ((graph-segment-group? #t))
  (let* ((g (make-graph-store ":memory:"))
         (u1 (graph-record-input! g "water the tulips"))
         (calls (call! g (list u1) "ls"))
         (rs (answer! g calls "invoice totals"))
         (r1 (graph-record-reply! g u1 rs "done"))
         (yes (graph-record-input! g "Yes, do it"))
         (r2 (graph-record-reply! g yes (list yes) "did it"))
         (new (graph-record-input! g "renew the staging certificate"))
         (r3 (graph-record-reply! g new (list new) "renewed"))
         (short (graph-record-input! g "certificate?"))
         (back (graph-record-input! g "tulips and water again")))
    (assert-equal "a turn's reasoning, call, result and reply join its user line"
                  (map (lambda (id) (group-at g id)) (list u1 2 (cdar calls) (car rs) r1)) (list u1 u1 u1 u1 u1))
    (assert-equal "a line with no topic stays" (group-at g yes) u1)
    (assert-equal "and so does its reply" (group-at g r2) u1)
    (assert-equal "a line on something new starts a group" (map (lambda (id) (group-at g id)) (list new r3)) (list new new))
    (assert-equal "one topic word is too few to leave" (group-at g short) new)
    (assert-equal "a line on an old topic goes back to its group" (group-at g back) u1)
    (let ((long (graph-record-input! g (string-append "staging certificate " (make-string 1000 #\x)))))
      (assert-equal "a line too long to be matched yet stays" (group-at g long) u1)))
  ;; Each is on the topic of an older group, or on none, so a step placed
  ;; before its edges are written would land elsewhere.
  (let* ((g (make-graph-store ":memory:"))
         (old (graph-record-input! g "renew staging certificate"))
         (new (graph-record-input! g "water garden tulips"))
         (calls (graph-record-calls! g (list new) '()
                  (list (vector (cons "type" "tool_use") (cons "id" "t1") (cons "name" "read_file")
                                (cons "input" (vector (cons "path" "parrots/granite/invoices"))))))))
    (assert-equal "a call goes with what triggered it, whatever its input" (group-at g (cdar calls)) new)
    (assert-equal "a result on an older topic goes to that topic's group"
                  (group-at g (car (answer! g calls "renew staging certificate"))) old))
  (parameterize ((graph-related-floor 1))
    (let* ((g (make-graph-store ":memory:"))
           (a (graph-record-input! g "water the tulips"))
           (b (graph-record-input! g "certificate?")))
      (assert-equal "the floor says how many words are too few" (group-at g b) b))))
(let* ((g (make-graph-store ":memory:"))
       (u (graph-record-input! g "water the tulips"))
       (r (graph-record-reply! g u (list u) "done")))
  (assert-equal "with --segment input no step is placed" (map (lambda (id) (group-at g id)) (list u r)) (list u r)))

(display "\nTest 21: with graph-procedures? on, a program that ran leaves its procedures\n")
;; Records one call of tool and what it returned.
(define (record-program! g tool code)
  (let* ((input (vector (cons "code" code)))
         (calls (graph-record-calls! g '() '()
                  (list (vector (cons "type" "tool_use") (cons "id" "p") (cons "name" tool) (cons "input" input))))))
    (graph-record-results! g calls
      (list (vector (cons "type" "tool_result") (cons "tool_use_id" "p")
                    (cons "content" (if (string=? tool "execute_scheme_code") (eval-scheme code) "{\"result\": \"1\"}")))))))
(define (stored-procedures g)
  (map (lambda (id) (graph-node-description (graph-store-get g id))) (graph-store-procedures g)))
(define double "(define (double x) (* 2 x)) (double 4)")
(let ((g (make-graph-store ":memory:")))
  (graph-record-input! g "Double a number. Quickly.")
  (record-program! g "execute_scheme_code" double)
  (assert-equal "off, nothing is stored" (graph-store-count g) 3)
  (parameterize ((graph-procedures? #t))
    (assert-equal "the ids returned are the results' alone"
                  (map (lambda (id) (graph-node-kind (graph-store-get g id)))
                       (record-program! g "execute_scheme_code" double))
                  '("tool_result"))
    (assert-equal "on, it is, for the user's task" (stored-procedures g)
                  '("(double x)\nWritten for: Double a number.\nExample: (double 4) => 8"))
    (assert-equal "as one that only ran"
                  (graph-node-label (graph-store-get g (car (graph-store-procedures g))))
                  "procedure, ran, not proven correct")
    (record-program! g "execute_scheme_code" "(define (bad x) (car x)) (bad 5)")
    (record-program! g "execute_scheme_code" "(define (worse x) (system x)) (worse \"ls\")")
    (record-program! g "other" "(define (elsewhere) 1)")
    (assert-equal "not one that raised, was refused or went to another tool"
                  (length (stored-procedures g)) 1)))
;; A program that called recalled procedures leaves its own, whole.
(let ((g (make-graph-store ":memory:")))
  (graph-record-input! g "Count.")
  (parameterize ((graph-procedures? #t)
                 (recalled-procedures (list (cons "double" "(define (double x) (* 2 x))") (cons "unused" "(define (unused) 1)"))))
    (record-program! g "execute_scheme_code" "(define (four x) (double (double x))) (four 1)")
    (assert-equal "what it loaded is no procedure of its own" (stored-procedures g)
                  '("(four x)\nWritten for: Count.\nExample: (four 1) => 4"))
    (assert-equal "but is kept with those that call it"
                  (graph-node-body (graph-store-get g (car (graph-store-procedures g))))
                  "(define (double x) (* 2 x))\n(define (four x) (double (double x)))")
    (record-program! g "execute_scheme_code" "(define (g double) double) (g 1)")
    (assert-equal "one that loaded nothing brings nothing"
                  (graph-node-body (graph-store-get g (cadr (graph-store-procedures g)))) "(define (g double) double)")))
(parameterize ((graph-procedures? #t) (graph-segment-group? #t))
  (let ((g (make-graph-store ":memory:")))
    (graph-record-input! g "Halve a number.")
    ;; A question the model asked, and the user's answer.
    (graph-record-results! g
      (graph-record-calls! g '() '()
        (list (vector (cons "type" "tool_use") (cons "id" "q") (cons "name" "ask_user") (cons "input" (vector)))))
      (list (vector (cons "type" "tool_result") (cons "tool_use_id" "q") (cons "content" "round down"))))
    (record-program! g "execute_scheme_code" "(define (halve x) (quotient x 2))")
    (assert-equal "the task is what the user typed, not an answer" (stored-procedures g)
                  '("(halve x)\nWritten for: Halve a number."))))

(display "\nTest 11: an agent without a graph store writes nothing\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (client (make-llm-client "fake" base "dummy" 0))
       (agent (make-agent client "prompt" '() 5)))
  (script! base "[]")
  (assert-equal "agent-graph-store is #f" (agent-graph-store agent) #f)
  (assert-equal "reply" (agent-run agent "hi") "ok")
  (assert-equal "the store stays empty" (graph-store-count g) 0))

(http-post (string-append base "/shutdown") '() "")
(close-port server-stdin)
(remove-db path)
(test-exit)
