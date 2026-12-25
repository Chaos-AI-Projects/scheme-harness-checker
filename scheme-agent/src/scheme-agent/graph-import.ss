;; graph-import.ss
;; Brings the three kinds of file that earlier versions of the agent saved
;; into a new graph memory. The code that wrote them is gone, so this
;; library is what still knows their formats.
;;
;;   memory store  (--memory)  each row becomes a note node with its text
;;                             and time; its session id is dropped. The
;;                             JSON file the store's first version wrote is
;;                             read too
;;   knowledge base (--kb)     each entry becomes a note node; the topic is
;;                             its description, body and source its body
;;   conversation  (--load)    its messages become the nodes and edges the
;;                             agent loop would have recorded live
;;
;; The old files are only read; their rows stay. Embedding vectors are not carried over, because
;; the graph searches without them. Notes are written with no tool call,
;; so nothing besides a later revision hides them.

(library (scheme-agent graph-import)
  (export graph-import!
          graph-import-error-text
          graph-import-memory!
          graph-import-kb!
          graph-import-conversation!)
  (import (chezscheme)
          (scheme-agent graph-store)
          (scheme-agent graph-record)
          (scheme-agent llm-client)
          (scheme-agent agent-loop)
          (scheme-agent sqlite)
          (chaos json))

;; A condition as one line of text: its message with the irritants
  ;; formatted in when the message is a format string, or appended after
  ;; ": " when it is not.
  (define (graph-import-error-text e)
    (let ((msg (if (message-condition? e) (condition-message e) (format "~a" e)))
          (irritants (if (irritants-condition? e) (condition-irritants e) '())))
      (if (memv #\~ (string->list msg))
          (guard (ignored (#t msg)) (apply format #f msg irritants))
          (apply string-append msg
                 (map (lambda (x) (format ": ~a" x)) irritants)))))

  ;; Opening a missing path would create an empty database, so check first.
  (define (require-file! who path)
    (unless (file-exists? path)
      (error who "no such file" path)))

  ;; Rows of a query against the SQLite file at path, which is closed after.
  (define (read-rows who path sql)
    (require-file! who path)
    (let ((db (sqlite-open path)))
      (guard (e (#t (sqlite-close db) (raise e)))
        (let ((rows (sqlite-query db sql '())))
          (sqlite-close db)
          rows))))

  ;; Writes each (body at description-or-#f) as a note, in list order.
  ;; Returns how many it wrote.
  (define (add-notes! g notes)
    (let loop ((notes notes) (n 0))
      (if (null? notes)
          n
          (let* ((note (car notes))
                 (id (graph-store-add-node! g "note" (car note) (cadr note))))
            (when (caddr note)
              (graph-store-set-description! g id (caddr note)))
            (graph-relate! g id)
            (graph-place! g id)
            (loop (cdr notes) (+ n 1))))))

  ;; Each memory row as a note, oldest first.
  (define (read-memory path)
    (require-file! 'graph-import-memory! path)
    (if (json-object-file? path)
        (read-json-memory path)
        (map (lambda (r) (list (vector-ref r 0) (vector-ref r 1) #f))
             (read-rows 'graph-import-memory! path
               "SELECT text, created_at FROM memory ORDER BY created_at, rowid"))))

  ;; The first version of the memory store wrote a JSON object. A SQLite file starts
  ;; with "SQLite format 3".
  (define (json-object-file? path)
    (eqv? (char->integer #\{) (call-with-port (open-file-input-port path) get-u8)))

  ;; The entries of a JSON memory file as notes, in file order, which is
  ;; the order they were added in. The file holds no times, so the notes
  ;; take the time of the import.
  (define (read-json-memory path)
    (let ((entries (json-ref (call-with-input-file path json-read) "entries" #f))
          (at (time-second (current-time))))
      (unless entries
        (error 'graph-import-memory! "a JSON file with no memory entries" path))
      (map (lambda (e) (list (json-ref e "text") at #f)) (as-list entries))))

  ;; Writes each memory row as a note. Returns the count.
  (define (graph-import-memory! g path)
    (add-notes! g (read-memory path)))

  (define (cut s n)
    (if (> (string-length s) n) (substring s 0 n) s))

  ;; Each KB entry as a note, oldest first. A topic longer than a
  ;; description may be is cut to the limit.
  (define (read-kb path)
    (map (lambda (r)
           (let ((topic (vector-ref r 0))
                 (body (vector-ref r 1))
                 (source (vector-ref r 2)))
             (list (if (string=? source "")
                       body
                       (string-append body "\n\nSource: " source))
                   (vector-ref r 3)
                   (cut topic graph-description-limit))))
         (read-rows 'graph-import-kb! path
           "SELECT topic, body, source, created_at FROM entry ORDER BY created_at, entry_id")))

  ;; Writes each KB entry as a note. Returns the count.
  (define (graph-import-kb! g path)
    (add-notes! g (read-kb path)))

  ;; JSON arrays may read as lists or vectors.
  (define (as-list x)
    (cond ((list? x) x) ((vector? x) (vector->list x)) (else '())))

  (define (blocks-of type content)
    (filter (lambda (b) (and (vector? b) (equal? (content-block-type b) type)))
            (as-list content)))

  ;; A user message's text: a string content, or its text blocks joined by
  ;; a blank line.
  (define (input-text content)
    (if (string? content)
        content
        (let loop ((parts (filter string? (map content-block-text (blocks-of "text" content))))
                   (out ""))
          (cond ((null? parts) out)
                ((string=? out "") (loop (cdr parts) (car parts)))
                (else (loop (cdr parts) (string-append out "\n\n" (car parts))))))))

  ;; An assistant reply's text, read as the live loop reads it: its text
  ;; blocks, or its thinking when it has no text.
  (define (reply-text content)
    (if (string? content) content (extract-text-or-thinking (as-list content))))

  ;; The message list of a saved conversation.
  (define (read-conversation file)
    (require-file! 'graph-import-conversation! file)
    (as-list (json-ref (call-with-input-file file json-read) "messages" '())))

  ;; Replays a saved conversation through the same recording calls the
  ;; agent loop makes, so its nodes and edges match a live run. A message
  ;; holding tool_use blocks becomes reasoning and tool_call nodes, one
  ;; holding tool_result blocks becomes tool_result nodes, another user
  ;; message is an input and another assistant message a reply. Before the
  ;; first input there is no input to join, so those nodes go in without
  ;; their triggered_by and result_of edges to it. received is what the next
  ;; assistant message points at, as in the loop. Conversations carry no
  ;; times, so the nodes take the time of the import. Returns the number
  ;; of nodes written.
  (define (graph-import-conversation! g file)
    (write-conversation! g (read-conversation file)))

  (define (write-conversation! g msgs)
    (let ((before (graph-store-count g)))
      (let loop ((msgs msgs) (input #f) (received '()) (calls '()))
        (unless (null? msgs)
          (let* ((m (car msgs))
                 (role (json-ref m "role" ""))
                 (content (json-ref m "content" "")))
            (cond
             ((and (string=? role "user") (pair? (blocks-of "tool_result" content)))
              (let ((ids (graph-record-results! g calls (blocks-of "tool_result" content))))
                (loop (cdr msgs) input (graph-next-received received ids) calls)))
             ((string=? role "user")
              (let ((id (graph-record-input! g (input-text content))))
                (loop (cdr msgs) id (list id) '())))
             ((and (string=? role "assistant") (pair? (blocks-of "tool_use" content)))
              (loop (cdr msgs) input received
                    (if input
                        (graph-record-calls! g received (as-list content)
                                             (blocks-of "tool_use" content))
                        (calls-without-input! g (blocks-of "tool_use" content)))))
             ((string=? role "assistant")
              (if input
                  (graph-record-reply! g input received (reply-text content))
                  (graph-store-add-node! g "reply" (reply-text content)))
              (loop (cdr msgs) input received calls))
             (else (loop (cdr msgs) input received calls))))))
      (- (graph-store-count g) before)))

  ;; tool_call nodes for calls made before any input, as the alist
  ;; graph-record-results! takes.
  (define (calls-without-input! g tool-use-blocks)
    (let loop ((blocks tool-use-blocks) (acc '()))
      (if (null? blocks)
          (reverse acc)
          (let* ((b (car blocks))
                 (id (graph-store-add-node! g "tool_call"
                       (string-append (content-block-tool-name b) " "
                                      (call-with-string-output-port
                                        (lambda (p) (json-write (content-block-tool-input b) p))))
                       #f (content-block-tool-name b))))
            (loop (cdr blocks) (cons (cons (content-block-tool-id b) id) acc))))))

  ;; Imports every source given (#f skips one): memory store, then
  ;; knowledge base, then conversation, so the conversation ends the
  ;; follows chain and its last turn is the recent tail. Only a graph with
  ;; no nodes takes an import, so running twice cannot import twice. Every
  ;; source is read and parsed before anything is written, and the
  ;; writing is one transaction, so a failed import leaves the graph empty.
  ;; A source that cannot be read is named in the error.
  ;; Returns an alist from source name to node count.
  (define (graph-import! g memory-path kb-path load-file)
    (let ((sources (filter cadr
                     (list (list "memory" memory-path read-memory add-notes!)
                           (list "kb" kb-path read-kb add-notes!)
                           (list "conversation" load-file read-conversation write-conversation!)))))
      (unless (null? sources)
        (let ((n (graph-store-count g)))
          (unless (= n 0)
            (error 'graph-import!
                   (format "the graph already holds ~a nodes; import only into a new graph" n)))))
      (let ((read (map (lambda (s)
                         (guard (e (#t (error 'graph-import!
                                              (format "cannot read the ~a source" (car s))
                                              (cadr s)
                                              (graph-import-error-text e))))
                           ((caddr s) (cadr s))))
                       sources)))
        ;; One transaction, so an error or a killed process part way
        ;; through leaves the graph as empty as it was.
        (call-with-sqlite-transaction (graph-store-db g)
          (lambda ()
            (let loop ((sources sources) (read read) (acc '()))
              (if (null? sources)
                  (reverse acc)
                  (let* ((s (car sources))
                         (n ((cadddr s) g (car read))))
                    (loop (cdr sources) (cdr read) (cons (cons (car s) n) acc))))))))))

  )
