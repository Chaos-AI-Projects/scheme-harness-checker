;; test-main.ss
;; main.ss on the graph memory, in memory and in a file, and
;; its importer. Runs main.ss as a child process whose stdin holds the
;; test's input, then closes. The endpoint is
;; embed-server.py, which answers the startup GET with 404; main.ss only
;; warns about that. Needs python3. The child's --libdirs come from
;; SCHEME_AGENT_LIBDIRS, which run-tests.sh sets.

(import (chezscheme)
        (scheme-agent http)
        (scheme-agent sqlite)
        (scheme-agent graph-store)
        (scheme-agent graph-context)
        (chaos json)
        (scheme-agent llm-client)
        (tests test-utils))

(define tests-dir
  (let ((dir (path-parent (car (command-line)))))
    (if (string=? dir "") "." dir)))

(define main-ss (string-append tests-dir "/../../main.ss"))

(define libdirs
  (or (getenv "SCHEME_AGENT_LIBDIRS")
      (error 'test-main "set SCHEME_AGENT_LIBDIRS to the --libdirs value")))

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

;; Run main.ss with extra arguments; return its output, stderr included.
(define (run-main base extra) (run-main-with base extra ""))

;; The same, with input typed at its REPL.
(define (run-main-with base extra input)
  (let-values (((to-stdin from-stdout from-stderr pid)
                (open-process-ports
                 (format "exec scheme --libdirs '~a' --program '~a' -- --endpoint ~a ~a 2>&1"
                         libdirs main-ss base extra)
                 (buffer-mode block)
                 (make-transcoder (utf-8-codec)))))
    (put-string to-stdin input)
    (close-port to-stdin)
    (let ((out (get-string-all from-stdout)))
      (if (eof-object? out) "" out))))

;; Run main.ss and return its exit status.
(define (main-status base extra)
  (let-values (((to-stdin from-stdout from-stderr pid)
                (open-process-ports
                 (format "scheme --libdirs '~a' --program '~a' -- --endpoint ~a ~a >/dev/null 2>&1; echo $?"
                         libdirs main-ss base extra)
                 (buffer-mode block)
                 (make-transcoder (utf-8-codec)))))
    (close-port to-stdin)
    (string->number (get-line from-stdout))))

(define (contains? s needle)
  (let ((n (string-length needle)))
    (let loop ((i 0))
      (and (<= (+ i n) (string-length s))
           (or (string=? (substring s i (+ i n)) needle)
               (loop (+ i 1)))))))

(define (remove-db path)
  (for-each (lambda (p) (when (file-exists? p) (delete-file p)))
            (list path (string-append path "-wal") (string-append path "-shm"))))

(define kb-path "/tmp/scheme-agent-main-kb.db")
(define graph-path "/tmp/scheme-agent-main-graph.db")
(define mem-path "/tmp/scheme-agent-main-mem.db")
(define conv-path "/tmp/scheme-agent-main-conv.json")
(define sources (string-append " --memory " mem-path " --kb " kb-path " --load " conv-path))

;; Copies of files the old stores wrote (see test-graph-import.ss): two
;; memory rows, two KB entries, and a conversation that makes seven nodes.
(define (copy-file! from to)
  (remove-db to)
  (call-with-port (open-file-output-port to)
    (lambda (out)
      (put-bytevector out (call-with-port (open-file-input-port from) get-bytevector-all)))))

(define (make-sources!)
  (for-each (lambda (name to) (copy-file! (string-append tests-dir "/fixtures/" name) to))
            '("old-memory.db" "old-kb.db" "old-conversation.json")
            (list mem-path kb-path conv-path)))

;; The content of the last message the model was sent.
(define (last-sent base)
  (let ((msgs (json-ref (json-read (open-string-input-port
                                    (cdr (http-get (string-append base "/last") '()))))
                        "messages" '())))
    (json-ref (car (last-pair msgs)) "content" "")))

(define (row-count path table)
  (let* ((db (sqlite-open path))
         (n (vector-ref (car (sqlite-query db (string-append "SELECT count(*) FROM " table) '())) 0)))
    (sqlite-close db)
    n))

(define (graph-count path) (row-count path "node"))

(define (sent-with base flag)
  (run-main-with base (string-append flag " --graph-memory " graph-path) "hello\n")
  (last-sent base))

;; The text of every summary in the graph file, "" for one not yet written.
(define (summary-texts path)
  (let* ((db (sqlite-open path))
         (rows (sqlite-query db "SELECT description FROM node WHERE kind = 'summary' ORDER BY node_id" '())))
    (sqlite-close db)
    (map (lambda (r) (vector-ref r 0)) rows)))

;; The kind of every node in the graph file, in order.
(define (node-kinds path)
  (let* ((db (sqlite-open path))
         (rows (sqlite-query db "SELECT kind FROM node ORDER BY node_id" '())))
    (sqlite-close db)
    (map (lambda (r) (vector-ref r 0)) rows)))

;; Fifty-two inputs, each related to the first, in a new graph file.
(define (make-unsplit-graph!)
  (remove-db graph-path)
  (let ((g (make-graph-store graph-path)))
    (do ((i 1 (+ i 1))) ((> i 52))
      (graph-store-add-node! g "input" (format "garden log entry ~a" i))
      (when (> i 1) (graph-store-add-edge! g i 1 "related" 1.0)))
    (sqlite-close (graph-store-db g))))

;; Has the server answer its next model calls with these texts, in order.
(define (script! base . texts)
  (http-post (string-append base "/script") '()
    (call-with-string-output-port
      (lambda (p)
        (json-write
         (map (lambda (t)
                (vector (cons "content" (list (vector (cons "type" "text") (cons "text" t))))
                        (cons "stop_reason" "end_turn")))
              texts)
         p)))))

;; The names of the tools main.ss offers the model with this flag.
(define (tools-offered base flag)
  (run-main-with base flag "hello\n")
  (map (lambda (t) (json-ref t "name" ""))
       (json-ref (json-read (open-string-input-port (cdr (http-get (string-append base "/last") '())))) "tools" '())))

(display "=== scheme-agent main.ss ===\n\n")
(let ((base (start-server)))
  (display "Test 1: with no flag the graph lives in memory\n")
  (let ((out (run-main-with base "" "the staging port is 6543\nwhich staging port?\n")))
    (assert-true "ready line says so"
                 (contains? out "ready (model: qwen3.5:latest, graph-memory: in memory, not saved)\n"))
    (assert-true "a later turn's context holds the earlier one"
                 (contains? (last-sent base) "the staging port is 6543"))
    (assert-true "no file named for it" (not (file-exists? ":memory:"))))
  (run-main-with base "" "which staging port?\n")
  (assert-equal "the next process starts empty" (last-sent base) "which staging port?")

  (display "\nTest 2: --memory, --kb and --load need a graph file to import into\n")
  (make-sources!)
  (for-each
   (lambda (flag path)
     (let ((out (run-main base (string-append flag " " path))))
       (assert-true (string-append flag " alone is refused")
                    (contains? out "Error: --memory, --kb and --load name old files to import; "))
       (assert-true (string-append flag " alone: no REPL") (not (contains? out "ready (model:"))))
     (assert-equal (string-append flag " alone exits 1")
                   (main-status base (string-append flag " " path)) 1))
   '("--memory" "--kb" "--load") (list mem-path kb-path conv-path))

  (assert-true "an empty path is no file either"
               (contains? (run-main base (string-append "--graph-memory '' --memory " mem-path))
                          "Error: --memory, --kb and --load name old files to import; "))

  (assert-true "an old store given as the graph is refused in one line"
               (contains? (run-main base (string-append "--graph-memory " mem-path))
                          "Error: a memory store or knowledge base, not a graph; import it with "))
  (assert-equal "and exits 1" (main-status base (string-append "--graph-memory " mem-path)) 1)

  (display "\nTest 3: --graph-memory names the graph's file\n")
  (remove-db graph-path)
  (let ((out (run-main-with base (string-append "--graph-memory " graph-path)
                            "the staging port is 6543\n")))
    (assert-true "ready line names the graph"
                 (contains? out (string-append "ready (model: qwen3.5:latest, graph-memory: "
                                               graph-path ")\n")))
    (assert-true "the graph file was created" (file-exists? graph-path)))
  (run-main-with base (string-append "--graph-memory " graph-path) "which staging port?\n")
  (assert-true "a later process recalls the fact"
               (contains? (last-sent base) "the staging port is 6543"))
  (run-main-with base (string-append "--max-context-chars 10 --graph-memory " graph-path)
                 "which staging port?\n")
  (assert-equal "--max-context-chars reaches the context builder"
                (last-sent base) "which staging port?")

  (display "\nTest 4: --graph-memory imports --memory, --kb and --load into a new graph\n")
  (make-sources!)
  (remove-db graph-path)
  (let ((out (run-main base (string-append "--graph-memory " graph-path sources))))
    (assert-true "import line counts each source"
                 (contains? out "graph-memory: imported memory 2, kb 2, conversation 7\n"))
    (assert-true "then the REPL starts"
                 (contains? out (string-append "ready (model: qwen3.5:latest, graph-memory: "
                                               graph-path ")\n")))
    (assert-equal "the graph holds all eleven nodes" (graph-count graph-path) 11)
    (assert-equal "the memory file is left as it was" (row-count mem-path "memory") 2)
    (assert-equal "the KB file is left as it was" (row-count kb-path "entry") 2))

  (display "\nTest 5: a graph that already holds nodes refuses a second import\n")
  (let ((out (run-main base (string-append "--graph-memory " graph-path sources))))
    (assert-true "refused" (contains? out "Error: the graph already holds 11 nodes"))
    (assert-true "no REPL" (not (contains? out "ready (model:"))))
  (assert-equal "the refusal exits 1"
                (main-status base (string-append "--graph-memory " graph-path sources)) 1)
  (assert-equal "nothing imported twice" (graph-count graph-path) 11)

  (display "\nTest 6: a missing source file is refused before anything is written\n")
  (remove-db graph-path)
  (let ((out (run-main base (string-append "--graph-memory " graph-path
                                           " --kb /tmp/scheme-agent-main-missing.db"))))
    (assert-true "refused" (contains? out "Error: "))
    (assert-true "no REPL" (not (contains? out "ready (model:")))
    (assert-true "the missing file was not created"
                 (not (file-exists? "/tmp/scheme-agent-main-missing.db")))
    (assert-true "the error names the source" (contains? out "kb"))
    (assert-equal "the graph holds no nodes"
                  (if (file-exists? graph-path) (graph-count graph-path) 0) 0))
  (assert-equal "the refusal exits 1"
                (main-status base (string-append "--graph-memory " graph-path
                                                 " --kb /tmp/scheme-agent-main-missing.db")) 1)

  (display "\nTest 7: the summaries are in context unless --summaries is off\n")
  (remove-db graph-path)
  (let ((g (make-graph-store graph-path)))
    (graph-store-add-node! g "input" "the staging port is 6543")
    (graph-store-set-groups! g '((1)))
    (graph-store-set-description! g 2 "the staging port")
    (sqlite-close (graph-store-db g)))
  (assert-true "by default there are" (contains? (sent-with base "")
                                                 (string-append graph-context-index-header "[2 summary] the staging port\n")))
  (assert-true "with off there are none"
               (not (contains? (sent-with base "--summaries off") graph-context-index-header)))
  (assert-true "with on there are" (contains? (sent-with base "--summaries on")
                                              (string-append graph-context-index-header "[2 summary] the staging port\n")))
  (assert-true "any other value is refused"
               (contains? (run-main base "--summaries yes")
                          "Error: --summaries must be on or off, got: yes"))
  (assert-equal "and exits 1" (main-status base "--summaries yes") 1)

  (display "\nTest 8: the default on a graph that has no summaries yet\n")
  (remove-db graph-path)
  (for-each
   (lambda (label extra)
     (let ((out (run-main-with base extra "hello\nwhat did I say?\n")))
       (assert-true (string-append label ": it answers") (contains? out "> ok\n"))
       (assert-true (string-append label ": without an error or a failed memory call")
                    (not (or (contains? out "Error") (contains? out "note:"))))))
   '("a new graph in memory" "a new graph file")
   (list "" (string-append "--graph-memory " graph-path)))
  (assert-equal "nothing to summarise yet" (summary-texts graph-path) '())

  ;; Written with summaries off: one group of 52 steps, never split.
  (make-unsplit-graph!)
  (let ((out (begin
               (script! base "ok" "no JSON here")
               (run-main-with base (string-append "--graph-memory " graph-path) "hello\n"))))
    (assert-true "a summary call that fails leaves the answer" (contains? out "\nok\n"))
    (assert-true "and is reported" (contains? out "note: a memory summary call failed")))
  (assert-equal "its summary waits" (summary-texts graph-path) '(""))

  (make-unsplit-graph!)
  (run-main-with base (string-append "--summaries off --graph-memory " graph-path) "hello\n")
  (assert-equal "off splits nothing" (summary-texts graph-path) '())
  ;; That turn added two steps, so this one's end at 56 and the summary is 57.
  (script! base "ok" "{\"57\": \"the garden log\"}")
  (run-main-with base (string-append "--graph-memory " graph-path) "hello\n")
  (assert-equal "the first turn by default writes the summary"
                (summary-texts graph-path) '("the garden log"))
  (assert-true "and the next process has it in context"
               (contains? (sent-with base "")
                          (string-append graph-context-index-header "[57 summary] the garden log\n")))

  (display "\nTest 9: --segment group records a user line as an ask_user result\n")
  (for-each
   (lambda (flag expected)
     (remove-db graph-path)
     (run-main-with base (string-append flag " --graph-memory " graph-path) "hello\n")
     (assert-equal (string-append "kinds with '" flag "'") (node-kinds graph-path) expected))
   '("" "--segment input" "--segment group")
   '(("input" "reply") ("input" "reply") ("tool_result" "reply")))
  (script! base "One." "Two.")
  (run-main-with base "--segment group" "garden tulips need water\nyes\n")
  (assert-equal "with group the next line goes on with the conversation" (last-sent base) "yes")
  (make-sources!)
  (remove-db graph-path)
  (run-main base (string-append "--segment group --graph-memory " graph-path " --load " conv-path))
  (assert-equal "an import follows the flag too" (car (node-kinds graph-path)) "tool_result")
  (assert-true "any other value is refused"
               (contains? (run-main base "--segment turn")
                          "Error: --segment must be input or group, got: turn"))
  (assert-equal "and exits 1" (main-status base "--segment turn") 1)

  (display "\nTest 10: the model can ask the user with --segment group only\n")
  (let ((others '("rest_api_call" "execute_scheme_code" "memory_search" "memory_get" "memory_note")))
    (assert-equal "input" (tools-offered base "") others)
    (assert-equal "group" (tools-offered base "--segment group")
                  (append (list-head others 2) '("ask_user") (list-tail others 2))))
  (remove-db graph-path)
  (http-post (string-append base "/script") '()
             "[{\"content\": [{\"type\": \"tool_use\", \"id\": \"q\", \"name\": \"ask_user\", \"input\": {\"question\": \"Which port?\"}}], \"stop_reason\": \"tool_use\"}]")
  (let ((out (run-main-with base (string-append "--segment group --graph-memory " graph-path)
                            "deploy it\n6543\n")))
    (assert-true "the question is printed, the next line answers it, and the model goes on"
                 (contains? out "> Which port?\n? ok\n> \nGoodbye.\n")))
  (assert-equal "the graph has the line, the question, the answer and the reply" (node-kinds graph-path)
                '("tool_result" "tool_call" "tool_result" "reply"))

  (display "\nTest 11: --procedures on keeps the procedures of a program and offers them later\n")
  (let ((call "[{\"content\": [{\"type\": \"tool_use\", \"id\": \"c\", \"name\": \"execute_scheme_code\", \"input\": {\"code\": \"~a\"}}], \"stop_reason\": \"tool_use\"}]")
        (task "add one to a number\n"))
    ;; The whole request that the last model call sent.
    (define (last-request) (cdr (http-get (string-append base "/last") '())))
    (define (turn flag code)
      (http-post (string-append base "/script") '() (format call code))
      (run-main-with base (string-append flag " --graph-memory " graph-path) task)
      (last-request))
    (define with-library
      (map (lambda (flag)
             (remove-db graph-path)
             (turn flag "(define (add-one n) (+ n 1)) (add-one 41)")
             (length (filter (lambda (k) (string=? k "procedure")) (node-kinds graph-path))))
           '("" "--procedures off" "--procedures on")))
    (assert-equal "a program's procedures are kept with on only" with-library '(0 0 1))
    (assert-true "a later process calls one it did not define"
                 (contains? (turn "--procedures on" "(add-one 6)") "\\\"result\\\": \\\"7\\\""))
    (run-main-with base (string-append "--procedures on --graph-memory " graph-path) task)
    (assert-true "and is told of it" (contains? (last-sent base) graph-context-procedures-header))
    (let ((sent (map (lambda (flag)
                       (remove-db graph-path)
                       (let ((g (make-graph-store graph-path)))
                         (graph-store-add-node! g "note" "a number is known" 1000)
                         (when (string=? flag "--procedures off")
                           (graph-store-add-procedure! g "add-one" "(define (add-one n) (+ n 1))" task #t 1000))
                         (sqlite-close (graph-store-db g)))
                       (run-main-with base (string-append flag " --graph-memory " graph-path) task)
                       (last-request))
                     '("" "--procedures off"))))
      (assert-equal "off, the request is the same byte for byte, library or not" (cadr sent) (car sent))
      (assert-true "and holds the memory" (contains? (car sent) "a number is known"))))
  (assert-true "any other value is refused"
               (contains? (run-main base "--procedures yes")
                          "Error: --procedures must be on or off, got: yes"))
  (assert-equal "and exits 1" (main-status base "--procedures yes") 1)

  (remove-db mem-path)
  (when (file-exists? conv-path) (delete-file conv-path))
  (remove-db kb-path)
  (remove-db graph-path)
  (http-post (string-append base "/shutdown") '() "")
  (close-port server-stdin))

(test-exit)
