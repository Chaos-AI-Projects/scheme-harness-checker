;; test-graph-import.ss
;; The importer that brings the memory store,
;; the knowledge base and a saved conversation into a new graph memory.
;; Memory rows and KB entries become note nodes that keep their old time;
;; a conversation becomes the chain of nodes the agent loop would have
;; recorded. The old files are read and left as they were. No Ollama.

(import (chezscheme)
        (scheme-agent graph-store)
        (scheme-agent graph-record)
        (scheme-agent graph-import)
        (scheme-agent llm-client)
        (scheme-agent sqlite)
        (chaos json)
        (tests test-utils))

(define tests-dir
  (let ((dir (path-parent (car (command-line)))))
    (if (string=? dir "") "." dir)))

(define (remove-db path)
  (for-each (lambda (p) (when (file-exists? p) (delete-file p)))
            (list path (string-append path "-wal") (string-append path "-shm"))))

(define graph-path "/tmp/scheme-agent-test-import-graph.db")
(define mem-path "/tmp/scheme-agent-test-import-mem.db")
(define kb-path "/tmp/scheme-agent-test-import-kb.db")
(define conv-path "/tmp/scheme-agent-test-import-conv.json")

(define (fresh-graph)
  (remove-db graph-path)
  (make-graph-store graph-path))

(define (nodes g)
  (map (lambda (id) (graph-store-get g id)) (reverse (graph-store-newest g 1000))))

(define (edge? g src dst kind)
  (and (graph-store-edge-weight g src dst kind) #t))

;; The old stores are gone. These files were written by their last
;; versions: old-memory.db and old-conversation.json by session-store.ss and
;; conversation.ss, old-kb.db by kb-store.ss, and old-memory.json by the
;; first version of the store, which wrote JSON. The tests work on copies, because
;; reading a WAL database writes files beside it.
(define (fixture name) (string-append tests-dir "/fixtures/" name))

(define (copy-file! from to)
  (remove-db to)
  (call-with-port (open-file-output-port to)
    (lambda (out)
      (put-bytevector out (call-with-port (open-file-input-port from) get-bytevector-all)))))

;; Two memory rows, the newer written first.
(define (make-memory-file!) (copy-file! (fixture "old-memory.db") mem-path))
(define (make-kb-file!) (copy-file! (fixture "old-kb.db") kb-path))
;; One turn with a tool call, then a second turn answered directly.
(define (make-conversation-file!) (copy-file! (fixture "old-conversation.json") conv-path))

;; A conversation file holding the messages given.
(define (write-conversation-file! msgs)
  (call-with-output-file conv-path
    (lambda (p) (json-write (vector (cons "system_prompt" "sys") (cons "messages" msgs)) p))
    'replace))

(define (count-rows path table)
  (let* ((db (sqlite-open path))
         (n (vector-ref (car (sqlite-query db (string-append "SELECT count(*) FROM " table) '())) 0)))
    (sqlite-close db)
    n))

(define (block . pairs) (list->vector pairs))

(display "=== graph-import ===\n\n")

(display "Test 1: memory rows become notes with their old time, oldest first\n")
(make-memory-file!)
(let* ((g (fresh-graph))
       (n (graph-import-memory! g mem-path))
       (ns (nodes g)))
  (assert-equal "two notes imported" n 2)
  (assert-equal "every node is a note" (map graph-node-kind ns) '("note" "note"))
  (assert-equal "bodies are the texts, oldest first" (map graph-node-body ns)
                '("Chaos prefers zebra-striped logs." "The deploy key rotates every Tuesday."))
  (assert-equal "times are the rows' times" (map graph-node-at ns) '(1000 2000))
  (assert-equal "the newer note follows the older"
                (edge? g (graph-node-id (cadr ns)) (graph-node-id (car ns)) "follows") #t)
  (assert-equal "an imported note is searchable"
                (map car (graph-store-search g "zebra" 5)) (list (graph-node-id (car ns))))
  (assert-equal "the memory file still holds both rows" (count-rows mem-path "memory") 2))

(display "\nTest 1b: a JSON memory file from the first version imports too, in file order\n")
(copy-file! (fixture "old-memory.json") mem-path)
(let* ((before (time-second (current-time)))
       (g (fresh-graph))
       (n (graph-import-memory! g mem-path))
       (ns (nodes g)))
  (assert-equal "two notes imported" n 2)
  (assert-equal "every node is a note" (map graph-node-kind ns) '("note" "note"))
  (assert-equal "bodies are the texts" (map graph-node-body ns)
                '("The archive room is on level 3." "Spare keys hang by the kiln."))
  (assert-true "the file holds no times, so the notes take the import's"
               (for-all (lambda (n) (<= before (graph-node-at n) (time-second (current-time)))) ns))
  (assert-true "the JSON file is not converted" (file-exists? mem-path))
  (assert-equal "its bytes are unchanged"
                (call-with-port (open-file-input-port mem-path) get-bytevector-all)
                (call-with-port (open-file-input-port (fixture "old-memory.json")) get-bytevector-all)))
(call-with-output-file mem-path (lambda (p) (display "{\"messages\": []}" p)) 'replace)
(assert-raises "a JSON file with no entries is not a memory file"
               (lambda () (graph-import-memory! (fresh-graph) mem-path)))
(call-with-output-file mem-path (lambda (p) (void)) 'replace)
(assert-raises "an empty file is not a memory file"
               (lambda () (graph-import-memory! (fresh-graph) mem-path)))

(display "\nTest 2: KB entries become notes described by their topic\n")
(make-kb-file!)
(let* ((g (fresh-graph))
       (n (graph-import-kb! g kb-path))
       (ns (nodes g))
       (ports (car ns))
       (quokka (cadr ns)))
  (assert-equal "two notes imported" n 2)
  (assert-equal "every node is a note" (map graph-node-kind ns) '("note" "note"))
  (assert-equal "the description is the topic" (graph-node-description ports) "Ollama ports")
  (assert-equal "the topic is final, not pending" (graph-node-pending? ports) #f)
  (assert-equal "the body holds body and source" (graph-node-body ports)
                "The spare instance listens on 22222.\n\nSource: /etc/example.conf")
  (assert-equal "an entry with no source has the body alone" (graph-node-body quokka)
                "Quokkas live on Rottnest.")
  (assert-equal "times are the entries' times" (map graph-node-at ns) '(3000 4000))
  (assert-equal "search finds an entry by its topic"
                (map car (graph-store-search g "quokka" 5)) (list (graph-node-id quokka)))
  (assert-equal "the KB file still holds both entries" (count-rows kb-path "entry") 2))

(display "\nTest 3: a KB topic over the description limit is cut to it\n")
(make-kb-file!)
(let ((db (sqlite-open kb-path)))
  (sqlite-run db "UPDATE entry SET topic = ? WHERE topic = 'Ollama ports'" (list (make-string 1200 #\t)))
  (sqlite-close db))
(let* ((g (fresh-graph)))
  (graph-import-kb! g kb-path)
  (assert-equal "description cut to the limit"
                (string-length (graph-node-description (car (nodes g))))
                graph-description-limit))

(display "\nTest 3b: with group segmentation an imported note is related by its description\n")
(make-kb-file!)
(let ((db (sqlite-open kb-path)))
  (sqlite-run db "UPDATE entry SET topic = 'Ollama server ports' WHERE topic = 'Ollama ports'" '())
  (sqlite-run db "UPDATE entry SET topic = 'Old ollama server ports' WHERE topic = 'Quokka facts'" '())
  (sqlite-close db))
(let ((g (fresh-graph)))
  (graph-import-kb! g kb-path)
  (assert-equal "not without it" (edge? g 2 1 "related") #f)
  (assert-equal "nor is it placed" (graph-store-group g 2) 2))
(let ((g (fresh-graph)))
  (parameterize ((graph-segment-group? #t)) (graph-import-kb! g kb-path))
  (assert-equal "the topics match, though the bodies do not" (edge? g 2 1 "related") #t)
  (assert-equal "so it is placed in the other's group" (graph-store-group g 2) 1))

(display "\nTest 4: a saved conversation becomes the nodes the loop would record\n")
(make-conversation-file!)
(let* ((g (fresh-graph))
       (n (graph-import-conversation! g conv-path))
       (ns (nodes g))
       (id (lambda (i) (graph-node-id (list-ref ns i)))))
  (assert-equal "seven nodes imported" n 7)
  (assert-equal "kinds in order" (map graph-node-kind ns)
                '("input" "reasoning" "tool_call" "tool_result" "reply" "input" "reply"))
  (assert-equal "reasoning joins thinking and text" (graph-node-body (list-ref ns 1))
                "I should count.\n\nLet me check.")
  (assert-equal "the call body is name and input" (graph-node-body (list-ref ns 2))
                "scheme_eval {\"code\": \"(+ 40 2)\"}")
  (assert-equal "the result body" (graph-node-body (list-ref ns 3)) "42")
  (assert-equal "the reply body" (graph-node-body (list-ref ns 4)) "There are 42 wombats.")
  (assert-equal "call triggered_by its input" (edge? g (id 2) (id 0) "triggered_by") #t)
  (assert-equal "call triggered_by its reasoning" (edge? g (id 2) (id 1) "triggered_by") #t)
  (assert-equal "result result_of its call" (edge? g (id 3) (id 2) "result_of") #t)
  (assert-equal "reply result_of its input" (edge? g (id 4) (id 0) "result_of") #t)
  (assert-equal "second reply result_of the second input" (edge? g (id 6) (id 5) "result_of") #t)
  (assert-equal "second reply not joined to the first input" (edge? g (id 6) (id 0) "result_of") #f)
  (assert-equal "second input related to the first" (edge? g (id 5) (id 0) "related") #t))

(display "\nTest 4b: with group segmentation the import records as the loop would\n")
(let ((g (fresh-graph)))
  (parameterize ((graph-segment-group? #t)) (graph-import-conversation! g conv-path))
  (let ((id (lambda (i) (graph-node-id (list-ref (nodes g) i)))))
    (assert-equal "user lines are results" (map graph-node-kind (nodes g))
                  '("tool_result" "reasoning" "tool_call" "tool_result" "reply" "tool_result" "reply"))
    (assert-equal "reasoning triggered_by the user line" (edge? g (id 1) (id 0) "triggered_by") #t)
    (assert-equal "the reply triggered_by the tool's result" (edge? g (id 4) (id 3) "triggered_by") #t)
    (assert-equal "and not by the user line" (edge? g (id 4) (id 0) "triggered_by") #f)
    (assert-equal "which it answers" (edge? g (id 4) (id 0) "result_of") #t)
    (assert-equal "the next reply triggered_by the next user line" (edge? g (id 6) (id 5) "triggered_by") #t)
    (assert-equal "and by nothing older" (edge? g (id 6) (id 3) "triggered_by") #f)))

(display "\nTest 5: an assistant message before any input is kept without input edges\n")
(write-conversation-file!
 (list (make-message "assistant" (list (block (cons "type" "text") (cons "text" "Hello there."))))
       (make-message "assistant"
                     (list (block (cons "type" "tool_use") (cons "id" "tu-9")
                                  (cons "name" "rest_api") (cons "input" (block (cons "url" "x"))))))))
(let* ((g (fresh-graph))
       (n (graph-import-conversation! g conv-path)))
  (assert-equal "both kept" n 2)
  (assert-equal "the call carries its tool's name" (map graph-node-source (nodes g)) '(#f "rest_api"))
  (assert-equal "kinds" (map graph-node-kind (nodes g)) '("reply" "tool_call")))

(display "\nTest 5a: a message of another role is passed over\n")
(write-conversation-file!
 (list (make-message "user" "Hi")
       (make-message "system" "Be brief.")
       (make-message "assistant" "Hello.")))
(let ((g (fresh-graph)))
  (graph-import-conversation! g conv-path)
  (assert-equal "the reply still joins the input" (edge? g 2 1 "result_of") #t)
  (assert-equal "bodies" (map graph-node-body (nodes g)) '("Hi" "Hello.")))

(display "\nTest 5b: replies read as the live loop records them\n")
(write-conversation-file!
 (list (make-message "user" "Think about it")
       (make-message "assistant" (list (block (cons "type" "thinking") (cons "thinking" "deep thought"))))
       (make-message "user" "Two parts")
       (make-message "assistant" (list (block (cons "type" "text") (cons "text" "a"))
                                       (block (cons "type" "text") (cons "text" "b"))))
       (make-message "user" "Plain")
       (make-message "assistant" "a string reply")))
(let ((g (fresh-graph)))
  (graph-import-conversation! g conv-path)
  (assert-equal "thinking-only, text blocks and string replies"
                (map graph-node-body (filter (lambda (n) (equal? (graph-node-kind n) "reply")) (nodes g)))
                '("deep thought" "ab" "a string reply")))

(display "\nTest 6: graph-import! takes every source given, in order\n")
(make-memory-file!)
(make-kb-file!)
(make-conversation-file!)
(let* ((g (fresh-graph))
       (counts (graph-import! g mem-path kb-path conv-path)))
  (assert-equal "counts per source" counts '(("memory" . 2) ("kb" . 2) ("conversation" . 7)))
  (assert-equal "eleven nodes" (graph-store-count g) 11)
  (assert-equal "memory, then KB, then conversation"
                (map graph-node-kind (list-head (nodes g) 5))
                '("note" "note" "note" "note" "input")))
(let* ((g (fresh-graph))
       (counts (graph-import! g #f kb-path #f)))
  (assert-equal "only the KB given" counts '(("kb" . 2))))
(let* ((g (fresh-graph)))
  (assert-equal "nothing given imports nothing" (graph-import! g #f #f #f) '()))

(display "\nTest 7: a graph that already holds nodes refuses an import\n")
(let ((g (fresh-graph)))
  (graph-store-add-node! g "input" "already here")
  (assert-raises "refused" (lambda () (graph-import! g mem-path #f #f)))
  (assert-equal "nothing added" (graph-store-count g) 1)
  (assert-equal "no sources given is not an import, so no refusal"
                (graph-import! g #f #f #f) '()))

(display "\nTest 8: a missing source file is an error and is not created\n")
(let ((g (fresh-graph))
      (missing "/tmp/scheme-agent-test-import-missing.db"))
  (remove-db missing)
  (assert-raises "missing memory file" (lambda () (graph-import! g missing #f #f)))
  (assert-raises "missing KB file" (lambda () (graph-import! g #f missing #f)))
  (assert-raises "missing conversation" (lambda () (graph-import! g #f #f missing)))
  (assert-equal "not created" (file-exists? missing) #f)
  (assert-equal "nothing added" (graph-store-count g) 0))

(display "\nTest 9: a source that fails to read leaves the graph empty\n")
(make-memory-file!)
(make-kb-file!)
(call-with-output-file conv-path
  (lambda (p) (display "{\"messages\": [{\"role\": \"user\", \"cont" p))
  'replace)
(let ((g (fresh-graph)))
  (assert-raises "truncated conversation" (lambda () (graph-import! g mem-path kb-path conv-path)))
  (assert-equal "nothing written before the bad conversation" (graph-store-count g) 0)
  (assert-raises "memory file given as the KB" (lambda () (graph-import! g mem-path mem-path #f)))
  (assert-equal "nothing written before the bad KB" (graph-store-count g) 0)
  (call-with-output-file conv-path
    (lambda (p) (display "{\"messages\": [{\"role\": \"user\", \"content\": \"hi\"}, 1]}" p))
    'replace)
  (assert-raises "a conversation that parses but holds a bad message"
                 (lambda () (graph-import! g mem-path kb-path conv-path)))
  (assert-equal "nothing written before the bad message" (graph-store-count g) 0)
  (assert-equal "no edge written either"
                (sqlite-query (graph-store-db g) "SELECT count(*) FROM edge" '()) (list (vector 0)))
  (assert-equal "the error names the source"
                (guard (e (#t (condition-message e))) (graph-import! g #f mem-path #f) "no error")
                "cannot read the kb source"))

(display "\nTest 9b: a file of an old store is not opened as a graph\n")
(make-memory-file!)
(make-kb-file!)
(for-each
 (lambda (path table)
   (assert-true (string-append "refused: the " table " file")
                (string-contains (guard (e (#t (graph-import-error-text e))) (make-graph-store path) "no error")
                                 "import it with --memory or --kb"))
   (let ((db (sqlite-open path)))
     (assert-equal "no graph table was added"
                   (sqlite-query db "SELECT 1 FROM sqlite_master WHERE name = 'node'" '()) '())
     (sqlite-close db)))
 (list mem-path kb-path) '("memory" "entry"))
;; In an earlier version a store could be imported into its own file, which then holds
;; both kinds of table. That is a graph, and it still opens.
(let ((g (fresh-graph)))
  (graph-store-add-node! g "note" "kept")
  (sqlite-exec (graph-store-db g) "CREATE TABLE memory (text TEXT)")
  (sqlite-close (graph-store-db g)))
(assert-equal "a graph that also holds an old table opens"
              (graph-store-count (make-graph-store graph-path)) 1)

(display "\nTest 10: error text formats the irritants into the message\n")
(assert-equal "a format string"
              (guard (e (#t (graph-import-error-text e))) (error 'x "~s is not a string" 5))
              "5 is not a string")
(assert-equal "a plain message with irritants"
              (guard (e (#t (graph-import-error-text e))) (error 'x "no such file" "/a" "b"))
              "no such file: /a: b")
(assert-equal "a read failure carries the inner error, formatted"
              (guard (e (#t (graph-import-error-text e)))
                (graph-import! (fresh-graph) #f mem-path #f))
              (string-append "cannot read the kb source: " mem-path ": no such table: entry: 1"))

(remove-db graph-path)
(remove-db mem-path)
(remove-db kb-path)
(when (file-exists? conv-path) (delete-file conv-path))
(test-exit)
