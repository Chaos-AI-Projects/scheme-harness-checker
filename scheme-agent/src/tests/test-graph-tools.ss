;; test-graph-tools.ss
;; The memory_search, memory_get and
;; memory_note tools over the graph memory, and their wiring under
;; build-agent's graph path. No Ollama required: embed-server.py fakes
;; /v1/messages for the agent-loop tests. Needs python3.

(import (chezscheme)
        (scheme-agent tools graph)
        (scheme-agent graph-store)
        (scheme-agent graph-record)
        (scheme-agent graph-subgraph)
        (scheme-agent graph-context)
        (scheme-agent tool-registry)
        (scheme-agent agent-loop)
        (scheme-agent agent-setup)
        (scheme-agent llm-client)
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

(define (find-tool tools name)
  (find (lambda (t) (string=? (tool-name t) name)) tools))

(define (run tools name . kvs)
  ((tool-handler (find-tool tools name))
   (list->vector (let loop ((kvs kvs))
                   (if (null? kvs) '() (cons (cons (car kvs) (cadr kvs)) (loop (cddr kvs))))))))

(define (starts-with? s prefix)
  (and (>= (string-length s) (string-length prefix))
       (string=? (substring s 0 (string-length prefix)) prefix)))

(define (contains? s needle)
  (let ((n (string-length needle)))
    (let loop ((i 0))
      (and (<= (+ i n) (string-length s))
           (or (string=? (substring s i (+ i n)) needle)
               (loop (+ i 1)))))))

(define (count-nodes g) (graph-store-count g))

;; Edges other than follows, as (src dst kind weight), in a fixed order.
(define (edges g)
  (map (lambda (r) (list (vector-ref r 0) (vector-ref r 1) (vector-ref r 2) (vector-ref r 3)))
       (sqlite-query (graph-store-db g)
         "SELECT src, dst, kind, weight FROM edge WHERE kind NOT IN ('follows', 'summarises') ORDER BY src, dst, kind" '())))

(define (kinds g)
  (map (lambda (r) (vector-ref r 0))
       (sqlite-query (graph-store-db g) "SELECT kind FROM node WHERE kind <> 'summary' ORDER BY node_id" '())))

;; The id in "Noted as [17]."
(define (noted-id s)
  (let ((open (let loop ((i 0)) (if (char=? (string-ref s i) #\[) i (loop (+ i 1)))))
        (close (let loop ((i 0)) (if (char=? (string-ref s i) #\]) i (loop (+ i 1))))))
    (string->number (substring s (+ open 1) close))))

(define path "/tmp/scheme-agent-graph-tools-test.db")

(display "=== scheme-agent graph memory tools tests ===\n\n")

;; ---------------------------------------------------------------------------
(display "Test 1: the three tools, by name\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (tools (make-graph-tools g)))
  (assert-equal "three tools" (map tool-name tools) '("memory_search" "memory_get" "memory_note"))
  (assert-equal "search needs a query"
                (json-ref (tool-input-schema (find-tool tools "memory_search")) "required") '("query"))
  (assert-equal "get needs an id"
                (json-ref (tool-input-schema (find-tool tools "memory_get")) "required") '("id"))
  (assert-equal "note needs text"
                (json-ref (tool-input-schema (find-tool tools "memory_note")) "required") '("text")))

;; ---------------------------------------------------------------------------
(display "\nTest 2: memory_note writes a note joined to the current input\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (tools (make-graph-tools g))
       (old (graph-record-input! g "an older input"))
       (input (graph-record-input! g "the deploy port is 8443"))
       (out (parameterize ((graph-current-received (list input)))
              (run tools "memory_note" "text" "deploy port 8443")))
       (id (noted-id out)))
  (assert-true "it says which node it wrote" (starts-with? out "Noted as ["))
  (assert-equal "a note node" (graph-node-kind (graph-store-get g id)) "note")
  (assert-equal "its body is the text" (graph-node-body (graph-store-get g id)) "deploy port 8443")
  (assert-equal "one edge, triggered_by to the current input, weight 1"
                (filter (lambda (e) (= (car e) id)) (edges g))
                (list (list id input "triggered_by" 1.0)))
  (assert-true "not to an older input" (not (assv old (map cdr (edges g))))))

(display "\nTest 3: a source is kept in the body\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (tools (make-graph-tools g))
       (id (noted-id (run tools "memory_note" "text" "port 8443" "source" "/etc/deploy.conf"))))
  (assert-equal "text, a blank line, then the source"
                (graph-node-body (graph-store-get g id)) "port 8443\n\nSource: /etc/deploy.conf")
  (let ((id2 (noted-id (run tools "memory_note" "text" "port 9000" "source" (make-json-null)))))
    (assert-equal "a null source is no source" (graph-node-body (graph-store-get g id2)) "port 9000"))
  (let ((id3 (noted-id (run tools "memory_note" "text" "port 9001" "source" "  "))))
    (assert-equal "a blank source is no source" (graph-node-body (graph-store-get g id3)) "port 9001")))

(display "\nTest 4: without a current input the note stands alone\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (tools (make-graph-tools g))
       (_ (graph-record-input! g "something"))
       (id (noted-id (run tools "memory_note" "text" "loose fact"))))
  (assert-equal "the parameter is unset outside a turn" (graph-current-received) '())
  (assert-equal "no edge but follows" (filter (lambda (e) (= (car e) id)) (edges g)) '()))

(display "\nTest 5: memory_note refuses blank or missing text and writes nothing\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (tools (make-graph-tools g)))
  (assert-true "blank" (starts-with? (run tools "memory_note" "text" "   ") "Error:"))
  (assert-true "missing" (starts-with? (run tools "memory_note") "Error:"))
  (assert-true "null" (starts-with? (run tools "memory_note" "text" (make-json-null)) "Error:"))
  (assert-true "not a string" (starts-with? (run tools "memory_note" "text" 17) "Error:"))
  (assert-equal "no node written" (count-nodes g) 0))

;; ---------------------------------------------------------------------------
(display "\nTest 6: a note revises an older note by a revises edge\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (tools (make-graph-tools g))
       (old (noted-id (run tools "memory_note" "text" "deploy port 8443")))
       (out (run tools "memory_note" "text" "deploy port 9443" "revises" old))
       (new (noted-id out)))
  (assert-true "the reply names both" (and (contains? out (number->string new))
                                           (contains? out (number->string old))))
  (assert-equal "the old note is untouched" (graph-node-body (graph-store-get g old)) "deploy port 8443")
  (assert-equal "a revises edge from the new note to the old"
                (edges g) (list (list new old "revises" 1.0)))
  (assert-equal "a whole float id is read as that id"
                (run tools "memory_note" "text" "deploy port 11443" "revises" (inexact old))
                (format "Noted as [~a], revising [~a]." (+ new 1) old))
  (let ((new2 (noted-id (run tools "memory_note" "text" "deploy port 10443" "revises" (number->string new)))))
    (assert-equal "an id may come as a string" (length (edges g)) 3)
    (assert-true "the second revision points at the first"
                 (member (list new2 new "revises" 1.0) (edges g)))))

(display "\nTest 7: revises must name an existing note, or nothing is written\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (tools (make-graph-tools g))
       (input (graph-record-input! g "an input"))
       (before (count-nodes g)))
  (assert-equal "a node that is not a note"
                (run tools "memory_note" "text" "x" "revises" input)
                (format "Error: [~a user] is not a note" input))
  (assert-true "a node that does not exist"
               (starts-with? (run tools "memory_note" "text" "x" "revises" 99) "Error:"))
  (assert-true "not an id"
               (starts-with? (run tools "memory_note" "text" "x" "revises" "kb-3") "Error:"))
  (assert-true "zero" (starts-with? (run tools "memory_note" "text" "x" "revises" 0) "Error:"))
  (assert-equal "nothing written" (count-nodes g) before)
  (let ((id (noted-id (run tools "memory_note" "text" "x" "revises" (make-json-null)))))
    (assert-equal "a null revises is no revision" (filter (lambda (e) (= (car e) id)) (edges g)) '())))

;; ---------------------------------------------------------------------------
(display "\nTest 8: memory_search returns ids, kinds and descriptions\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (tools (make-graph-tools g))
       (a (graph-store-add-node! g "input" "which port does staging use"))
       (b (graph-store-add-node! g "tool_result" (string-append "staging " (make-string 1500 #\x))))
       (c (graph-store-add-node! g "reply" "lunch is at noon"))
       (out (run tools "memory_search" "query" "staging")))
  (assert-true "the input, as [id kind] description"
               (contains? out (format "[~a user] which port does staging use" a)))
  (assert-true "the long result by its description"
               (contains? out (format "[~a result] staging x" b)))
  (assert-true "never the whole body"
               (not (contains? out (make-string 1001 #\x))))
  (assert-true "not a non-match" (not (contains? out "lunch")))
  (graph-store-set-description! g b "staging deploy log summary")
  (let ((out2 (run tools "memory_search" "query" "staging")))
    (assert-true "a generated description replaces the stand-in"
                 (contains? out2 (format "[~a result] staging deploy log summary" b))))
  (assert-equal "no match" (run tools "memory_search" "query" "zebra") "No matching nodes.")
  (assert-equal "no words" (run tools "memory_search" "query" "  ") "No matching nodes.")
  (assert-true "a multi-line description is indented"
               (let* ((d (graph-store-add-node! g "note" "staging line one\nline two"))
                      (o (run tools "memory_search" "query" "staging")))
                 (contains? o (format "[~a note] staging line one\n  line two" d)))))

(display "\nTest 9: memory_search takes k, default 5, at most 10\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (tools (make-graph-tools g)))
  (define (lines s) (length (filter (lambda (c) (char=? c #\newline)) (string->list s))))
  (do ((i 0 (+ i 1))) ((= i 15))
    (graph-store-add-node! g "input" (format "staging note ~a" i)))
  (assert-equal "default 5" graph-search-default-k 5)
  (assert-equal "max 10" graph-search-max-k 10)
  (assert-equal "five by default" (lines (run tools "memory_search" "query" "staging")) 5)
  (assert-equal "k 3" (lines (run tools "memory_search" "query" "staging" "k" 3)) 3)
  (assert-equal "k 50 is clamped to 10" (lines (run tools "memory_search" "query" "staging" "k" 50)) 10)
  (assert-equal "k 0 is raised to 1" (lines (run tools "memory_search" "query" "staging" "k" 0)) 1)
  (assert-equal "k null is the default"
                (lines (run tools "memory_search" "query" "staging" "k" (make-json-null))) 5))

(display "\nTest 10: memory_search leaves out a revised note, and still fills k\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (tools (make-graph-tools g))
       (old (noted-id (run tools "memory_note" "text" "deploy port 8443 deploy deploy")))
       (new (noted-id (run tools "memory_note" "text" "deploy port 9443" "revises" old)))
       (other (graph-store-add-node! g "input" "deploy tomorrow"))
       (out (run tools "memory_search" "query" "deploy" "k" 2)))
  (assert-true "the revision is found" (contains? out (format "[~a note]" new)))
  (assert-true "the revised note is not" (not (contains? out (format "[~a note]" old))))
  (assert-true "the next match fills its place" (contains? out (format "[~a user]" other)))
  ;; No revised note matches "zebra", so all k + 1 fetched hits are live.
  (graph-store-add-node! g "input" "zebra one")
  (graph-store-add-node! g "input" "zebra two")
  (graph-store-add-node! g "input" "zebra three")
  (assert-equal "never more than k, though more are fetched"
                (length (filter (lambda (c) (char=? c #\newline))
                                (string->list (run tools "memory_search" "query" "zebra" "k" 1))))
                1))

;; ---------------------------------------------------------------------------
(display "\nTest 11: memory_get returns the whole body\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (tools (make-graph-tools g))
       (body (string-append "log start\n" (make-string 5000 #\y) "\nlog end"))
       (id (graph-store-add-node! g "tool_result" body))
       (out (run tools "memory_get" "id" id)))
  (assert-true "the header names id and kind" (starts-with? out (format "[~a result]" id)))
  (assert-true "the whole body follows" (contains? out (string-append "\n" body)))
  (assert-true "a string id works" (equal? (run tools "memory_get" "id" (number->string id)) out))
  (assert-equal "an unknown id" (run tools "memory_get" "id" 99) "No node 99.")
  (assert-true "not an id" (starts-with? (run tools "memory_get" "id" "abc") "Error:"))
  (assert-true "a negative id" (starts-with? (run tools "memory_get" "id" -3) "Error:"))
  (assert-true "a fraction" (starts-with? (run tools "memory_get" "id" 1.5) "Error:"))
  (assert-true "missing" (starts-with? (run tools "memory_get") "Error:"))
  (assert-true "zero is not an id" (starts-with? (run tools "memory_get" "id" 0) "Error:"))
  (assert-true "\"0\" is not an id" (starts-with? (run tools "memory_get" "id" "0") "Error:"))
  (do ((i 0 (+ i 1))) ((= i 15)) (graph-store-add-node! g "input" (format "filler ~a" i)))
  (assert-true "a two-digit string id is read in base 10"
               (starts-with? (run tools "memory_get" "id" "12") "[12 user] written"))
  (assert-true "so is a two-digit number"
               (contains? (run tools "memory_get" "id" 12) "\nfiller 10")))

(display "\nTest 12: memory_get on a revised note names its revision\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (tools (make-graph-tools g))
       (old (noted-id (run tools "memory_note" "text" "port 8443")))
       (new (noted-id (run tools "memory_note" "text" "port 9443" "revises" old))))
  (assert-true "the old note says what revised it"
               (contains? (run tools "memory_get" "id" old) (format "revised by [~a]" new)))
  (assert-true "the new note does not"
               (not (contains? (run tools "memory_get" "id" new) "revised by"))))

;; ---------------------------------------------------------------------------
(define base (start-server))

(display "\nTest 13: build-agent's graph path gives the three tools and the prompt addendum\n")
(remove-db path)
(let* ((client (make-llm-client "fake" base "dummy" 0))
       (base-tool (make-tool "lookup" "Look up." (vector (cons "type" "object")) (lambda (i) "x")))
       (agent (build-agent client "prompt" (list base-tool) 5 path)))
  (assert-equal "base tools then the three"
                (map tool-name (agent-tools agent))
                '("lookup" "memory_search" "memory_get" "memory_note"))
  (assert-equal "the prompt gains the addendum"
                (agent-system-prompt agent)
                (string-append "prompt\n\n" graph-tools-prompt-addendum))
  (assert-true "the addendum names all three tools"
               (and (contains? graph-tools-prompt-addendum "memory_search")
                    (contains? graph-tools-prompt-addendum "memory_get")
                    (contains? graph-tools-prompt-addendum "memory_note")
                    (contains? graph-tools-prompt-addendum "revises"))))

(display "\nTest 14: a note written during a turn joins that turn's input\n")
(remove-db path)
(let* ((client (make-llm-client "fake" base "dummy" 0))
       (agent (build-agent client "prompt" '() 5 path))
       (g (agent-graph-store agent)))
  (script! base "[]")
  (agent-run agent "first turn")
  (script! base (string-append
                 "[{\"content\": [{\"type\": \"tool_use\", \"id\": \"n1\", \"name\": \"memory_note\","
                 " \"input\": {\"text\": \"the deploy port is 8443\"}}],"
                 " \"stop_reason\": \"tool_use\"}]"))
  (agent-run agent "remember the deploy port is 8443")
  (assert-equal "the turn's nodes, the note between call and result"
                (kinds g) '("input" "reply" "input" "tool_call" "note" "tool_result" "reply"))
  (let* ((ids (map (lambda (r) (vector-ref r 0))
                   (sqlite-query (graph-store-db g) "SELECT node_id FROM node ORDER BY node_id" '())))
         (second-input (list-ref ids 2))
         (note (list-ref ids 4)))
    (assert-true "the note is joined to the second input"
                 (member (list note second-input "triggered_by" 1.0) (edges g)))
    (assert-equal "and to its own call by result_of, nothing else"
                  (filter (lambda (e) (= (car e) note)) (edges g))
                  (list (list note second-input "triggered_by" 1.0)
                        (list note (list-ref ids 3) "result_of" 1.0))))
  (assert-equal "the parameter is unset after the turn" (graph-current-received) '()))

;; Two shared topic words make a match, so that the texts below can be short.
(graph-related-floor 2)
(display "\nTest 14b: with group segmentation a note joins every result the model had just received\n")
(remove-db path)
(parameterize ((graph-segment-group? #t))
  (let* ((client (make-llm-client "fake" base "dummy" 0))
         (agent (build-agent client "prompt" '() 5 path))
         (g (agent-graph-store agent)))
    (script! base (string-append
                   "[{\"content\": [{\"type\": \"tool_use\", \"id\": \"a\", \"name\": \"memory_get\", \"input\": {\"id\": 1}},"
                   " {\"type\": \"tool_use\", \"id\": \"b\", \"name\": \"memory_get\", \"input\": {\"id\": 1}}],"
                   " \"stop_reason\": \"tool_use\"},"
                   " {\"content\": [{\"type\": \"tool_use\", \"id\": \"n\", \"name\": \"memory_note\","
                   " \"input\": {\"text\": \"the deploy port is 8443\"}}], \"stop_reason\": \"tool_use\"}]"))
    (agent-run agent "look twice, then note it")
    (assert-equal "nodes" (kinds g)
                  '("tool_result" "tool_call" "tool_call" "tool_result" "tool_result"
                    "tool_call" "note" "tool_result" "reply"))
    (assert-equal "the note's edges: both results and its call, not the user line"
                  (filter (lambda (e) (= (car e) 7)) (edges g))
                  '((7 4 "triggered_by" 1.0) (7 5 "triggered_by" 1.0) (7 6 "result_of" 1.0)))))

(display "\nTest 14c: with group segmentation a note is related to earlier notes on its topic\n")
(parameterize ((graph-segment-group? #t))
  (let* ((g (make-graph-store ":memory:"))
         (tools (make-graph-tools g))
         (a (graph-store-add-node! g "note" "deploy port 8443"))
         (_ (run tools "memory_note" "text" "the deploy port is closed"))
         (__ (run tools "memory_note" "text" "deploy port 9443" "revises" a)))
    (assert-true "joined to the note it matches" (graph-store-edge-weight g 2 a "related"))
    (assert-true "a correction too" (graph-store-edge-weight g 3 2 "related"))
    (assert-equal "but not to the note it corrects" (graph-store-edge-weight g 3 a "related") #f)
    (assert-equal "and each is placed in the group of the note it joins"
                  (map (lambda (id) (graph-store-group g id)) (list a 2 3)) (list a a a))))

(display "\nTest 14d: what the memory tools write around a memory is no topic\n")
;; At a floor of one, a single word the tools wrote in both would join them.
(parameterize ((graph-segment-group? #t) (graph-related-floor 1))
  (let* ((g (make-graph-store ":memory:"))
         (tools (make-graph-tools g)))
    ;; Runs the tool as the loop does, its call recorded first, so that a
    ;; search finds its own call. Returns the result's id.
    (define (result! name . kvs)
      (let* ((call (graph-store-add-node! g "tool_call" (format "~a ~s" name kvs) #f name))
             (text (apply run tools name kvs)))
        (returned! name call text)))
    (define (returned! name call text)
      (car (graph-record-results! g (list (cons "k" call))
             (list (vector (cons "type" "tool_result") (cons "tool_use_id" "k") (cons "content" text))))))
    (define (related id)
      (map (lambda (r) (vector-ref r 0))
           (sqlite-query (graph-store-db g) "SELECT dst FROM edge WHERE src = ? AND kind = 'related' ORDER BY dst" (list id))))
    (let* ((tulips (graph-store-add-node! g "tool_result" "{\"status\": 200, \"body\": \"tulips bloom early\"}" #f "rest_api_call"))
           (invoices (graph-store-add-node! g "tool_result" "{\"status\": 200, \"body\": \"invoices arrive late\"}" #f "rest_api_call"))
           (n1 (graph-store-add-node! g "note" "parrots"))
           (n2 (graph-store-add-node! g "note" "granite"))
           (r1 (result! "memory_note" "text" "parrots talk" "revises" n1))
           (r2 (result! "memory_note" "text" "granite cracks" "revises" n2))
           (s0 (result! "memory_search" "query" "nothing"))
           (s00 (result! "memory_search" "query" "nowhere"))
           (s1 (result! "memory_search" "query" "tulips"))
           (s2 (result! "memory_search" "query" "invoices"))
           (g1 (result! "memory_get" "id" n1))
           (g2 (result! "memory_get" "id" n2))
           (g3 (result! "memory_get" "id" tulips))
           (rules (graph-store-add-node! g "note" "written rules [draft for granite"))
           (s3 (parameterize ((graph-related-floor 4)) (result! "memory_search" "query" "rules"))))
      (assert-equal "two receipts for a corrected note" (related r2) '())
      (assert-equal "two searches that found nothing" (related s00) '())
      (assert-equal "a search joins the step it found" (related s1) (list tulips))
      (assert-equal "and not another search" (related s2) (list invoices))
      (assert-equal "a revised note read joins its correction, not another read on that day"
                    (related g2) (graph-store-revisers g n2))
      (assert-equal "a found memory counts whole, first word and brackets too" (related s3) (list rules))
      (assert-equal "ids that no step has, and lines that are no label, list nothing"
                    (related (returned! "memory_get" (graph-store-add-node! g "tool_call" "memory_get {}" #f "memory_get")
                                        "[99999999999999999999999 note]\n[0 note]\n[\n[3\n[3] tulips\n[ 3] tulips\n(3 tulips"))
                    '())
      (assert-equal "a node read joins that node, and the search for it" (related g3) (list tulips s1)))))

(display "\nTest 14e: which listed steps give a result its topic\n")
(parameterize ((graph-segment-group? #t))
  (let* ((g (make-graph-store ":memory:"))
         (_ (let loop ((i 0)) (when (< i 9) (graph-store-add-node! g "note" "granite") (loop (+ i 1)))))
         (ten (graph-store-add-node! g "note" "tulips bloom"))
         (found (graph-store-add-node! g "tool_result" "[10 note] tulips bloom" #f "memory_search"))
         (again (graph-store-add-node! g "tool_result" "[11 result memory_search] [10 note] tulips bloom" #f "memory_get")))
    (graph-relate! g found)
    (graph-relate! g again)
    (assert-true "a note whose id holds a zero" (graph-store-edge-weight g found ten "related"))
    (assert-equal "not what a memory tool returned before" (graph-store-edge-weight g again ten "related") #f)))

(display "\nTest 15: the parameter is unset after a turn that raises\n")
(remove-db path)
(let* ((client (make-llm-client "fake" "http://127.0.0.1:1" "dummy" 0))
       (agent (build-agent client "prompt" '() 5 path)))
  (guard (e (#t #f)) (agent-run agent "a turn that cannot reach the model"))
  (assert-equal "unset" (graph-current-received) '()))

(display "\nTest 16: a note joins its own call by result_of when graph-current-call is set\n")
(remove-db path)
(let* ((g (make-graph-store path))
       (tools (make-graph-tools g))
       (call (graph-store-add-node! g "tool_call" "memory_note {}"))
       (id (noted-id (parameterize ((graph-current-call call))
                       (run tools "memory_note" "text" "a fact")))))
  (assert-equal "the parameter is unset outside a call" (graph-current-call) #f)
  (assert-equal "one result_of edge to the call"
                (filter (lambda (e) (= (car e) id)) (edges g))
                (list (list id call "result_of" 1.0))))

(display "\nTest 17: a revised note's text is hidden with its call, from context and search\n")
(remove-db path)
(let* ((client (make-llm-client "fake" base "dummy" 0))
       (agent (build-agent client "prompt" '() 5 path))
       (g (agent-graph-store agent))
       (tools (agent-tools agent)))
  (script! base (string-append
                 "[{\"content\": [{\"type\": \"tool_use\", \"id\": \"n1\", \"name\": \"memory_note\","
                 " \"input\": {\"text\": \"zebra port is 8443\"}}],"
                 " \"stop_reason\": \"tool_use\"}]"))
  (agent-run agent "note the zebra port")
  (let ((old (vector-ref (car (sqlite-query (graph-store-db g)
                                "SELECT node_id FROM node WHERE kind = 'note'" '())) 0)))
    (script! base (string-append
                   "[{\"content\": [{\"type\": \"tool_use\", \"id\": \"n2\", \"name\": \"memory_note\","
                   " \"input\": {\"text\": \"zebra port is 9443\", \"revises\": " (number->string old) "}}],"
                   " \"stop_reason\": \"tool_use\"}]"))
    (agent-run agent "the zebra port changed"))
  (let ((ctx (graph-context-render g (graph-context-select g "zebra port" 100000)))
        (found (run tools "memory_search" "query" "zebra" "k" 10)))
    (assert-true "the context holds the new port" (contains? ctx "9443"))
    (assert-true "the context never shows the old port" (not (contains? ctx "8443")))
    (assert-true "search finds the new port" (contains? found "9443"))
    (assert-true "search never shows the old port" (not (contains? found "8443")))))

(display "\nTest 18: notes in one message are written in the model's order\n")
(remove-db path)
(let* ((client (make-llm-client "fake" base "dummy" 0))
       (agent (build-agent client "prompt" '() 5 path))
       (g (agent-graph-store agent)))
  (script! base (string-append
                 "[{\"content\": ["
                 "{\"type\": \"tool_use\", \"id\": \"a\", \"name\": \"memory_note\", \"input\": {\"text\": \"first\"}},"
                 "{\"type\": \"tool_use\", \"id\": \"b\", \"name\": \"memory_note\", \"input\": {\"text\": \"second\"}},"
                 "{\"type\": \"tool_use\", \"id\": \"c\", \"name\": \"memory_note\", \"input\": {\"text\": \"third\"}},"
                 "{\"type\": \"tool_use\", \"id\": \"d\", \"name\": \"memory_note\", \"input\": {\"text\": \"fourth\"}}"
                 "], \"stop_reason\": \"tool_use\"}]"))
  (agent-run agent "four notes")
  (assert-equal "note bodies in order"
                (map (lambda (r) (vector-ref r 0))
                     (sqlite-query (graph-store-db g) "SELECT body FROM node WHERE kind = 'note' ORDER BY node_id" '()))
                '("first" "second" "third" "fourth"))
  (let ((pairs (sqlite-query (graph-store-db g)
                 "SELECT n.body, c.body FROM edge e JOIN node n ON n.node_id = e.src JOIN node c ON c.node_id = e.dst
                  WHERE n.kind = 'note' AND e.kind = 'result_of' ORDER BY n.node_id" '())))
    (assert-equal "each note joins the call that wrote it"
                  (map (lambda (r) (and (contains? (vector-ref r 1) (vector-ref r 0)) #t)) pairs)
                  '(#t #t #t #t))))

(display "\nTest 13: memory_get on a summary lists its group\n")
(let* ((g (make-graph-store ":memory:")) (tools (make-graph-tools g)))
  (for-each (lambda (n) (graph-store-add-node! g (car n) (cdr n) 0))
            '(("input" . "port?") ("note" . "port 5433") ("note" . "port 6544\nsays ops") ("reply" . "ok")))
  (graph-store-add-edge! g 3 2 "revises" 1.0 0)
  (graph-store-set-groups! g '((1 2 3 4)))
  (graph-store-set-description! g 5 "the database's port")
  (assert-equal "its text, then its steps without the revised note"
                (run tools "memory_get" "id" 5)
                "[5 summary] the database's port\n[1 user] port?\n[3 note] port 6544\n  says ops\n[4 reply] ok\n")
  (assert-equal "memory_search finds the summary"
                (parameterize ((graph-summaries? #t)) (run tools "memory_search" "query" "database"))
                "[5 summary] the database's port\n")
  (assert-equal "but not with summaries off"
                (run tools "memory_search" "query" "database") "No matching nodes.")
  (assert-true "a summary cannot be revised"
               (contains? (run tools "memory_note" "text" "x" "revises" 5)
                          "Error: [5 summary] is not a note")))
(let* ((g (make-graph-store ":memory:")) (tools (make-graph-tools g)) (ids (map (lambda (i) (+ i 1)) (iota 40))))
  (for-each (lambda (i) (graph-store-add-node! g "input" (make-string 990 #\x) 0)) ids)
  (graph-store-set-groups! g (list ids))
  (graph-store-set-description! g 41 "much")
  (let ((out (run tools "memory_get" "id" 41)))
    (assert-true "a large group is cut" (<= (string-length out) (+ graph-get-group-limit 200)))
    (assert-true "but not to nothing" (contains? out "[19 user]"))
    (assert-true "and says how much is left out"
                 (contains? out "21 more memories in this group; find them with memory_search."))))

(let* ((g (make-graph-store ":memory:")) (tools (make-graph-tools g)) (ids (map (lambda (i) (+ i 1)) (iota 21))))
  (define (add! n) (graph-store-add-node! g "input" (make-string n #\x) 0))
  (define fixed (+ (string-length "[22 summary] much\n")
                   (apply + (map (lambda (id) (string-length (format "[~a user] \n" id))) ids))))
  (assert-equal "a group is listed up to 20,000 characters" graph-get-group-limit 20000)
  (do ((i 0 (+ i 1))) ((= i 20)) (add! 950))
  (add! (- graph-get-group-limit fixed (* 20 950)))
  (graph-store-set-groups! g (list ids))
  (graph-store-set-description! g 22 "much")
  (let ((out (run tools "memory_get" "id" 22)))
    (assert-equal "a group of exactly the limit is whole" (string-length out) graph-get-group-limit)
    (assert-true "with its last step" (contains? out "[21 user]")))
  (assert-true "memory_get tells the model what a summary gives"
               (contains? (tool-description (find (lambda (t) (string=? (tool-name t) "memory_get")) tools))
                          "For a summary, lists the memories it covers.")))

(display "\nA procedure can be corrected by a note, which hides it\n")
(let* ((g (make-graph-store ":memory:"))
       (note (tool-handler (find (lambda (t) (string=? (tool-name t) "memory_note")) (make-graph-tools g))))
       (p (graph-store-add-procedure! g "f" "(define (f) 1)" "(f)" #f)))
  (assert-equal "the note is taken" (note (vector (cons "text" "f is wrong") (cons "revises" p)))
                (format "Noted as [~a], revising [~a]." (+ p 1) p))
  (assert-equal "and the procedure is gone" (graph-store-procedures g) '())
  (sqlite-close (graph-store-db g)))

(close-port server-stdin)
(remove-db path)
(test-summary)
(test-exit)
