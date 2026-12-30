;; graph.ss
;; The agent's three memory tools.
;;
;;   memory_search  query -> matching nodes as "[id kind] description"
;;   memory_get     id    -> the node's whole body, or a summary's group
;;   memory_note    text, optional source and revises -> a new note node
;;
;; A note never changes. A note that corrects an older one names it in
;; revises, which adds a revises edge from the new note to the old one;
;; the context builder and memory_search then leave the old note out. A
;; stored procedure is corrected the same way.
;; A note joins the input of the turn that wrote it, or the results the
;; model had just received, by triggered_by edges, read from
;; graph-current-received, and the call that wrote it by a
;; result_of edge, read from graph-current-call. A revision hides that
;; call too, since its input holds the old text. None of the tools adds a recalled
;; edge: those are the context builder's, and more of them would crowd
;; the spread fanout.
;;
;; Bad input comes back to the model as a string starting with "Error:"
;; rather than raising, and writes nothing.

(library (scheme-agent tools graph)
  (export make-graph-tools
          graph-tools-prompt-addendum
          graph-search-default-k
          graph-search-max-k
          graph-get-group-limit)
  (import (chezscheme)
          (scheme-agent tool-registry)
          (scheme-agent graph-store)
          (scheme-agent graph-record)
          (scheme-agent graph-subgraph)
          (scheme-agent sqlite)
          (scheme-agent util)
          (only (chaos json) json-null?))

  (define graph-search-default-k 5)
  (define graph-search-max-k 10)

  ;; memory_get lists at most this many characters of a summary's group.
  (define graph-get-group-limit 20000)

  ;; build-agent appends this to the system prompt.
  (define graph-tools-prompt-addendum
    (string-append
     "Your memory is a graph of every step you have taken. Earlier turns appear as "
     "lines of [id kind] then a description. memory_search finds more of them, "
     "memory_get reads a node's whole body by id, and memory_note records something "
     "you will need again. To correct a note, write a new one with revises set to "
     "the old note's id."))

  ;; -------------------------------------------------------------------------
  ;; Schemas
  ;; -------------------------------------------------------------------------

  (define (prop type description)
    (vector (cons "type" type) (cons "description" description)))

  (define (schema props required)
    (vector (cons "type" "object")
            (cons "properties" (list->vector props))
            (cons "required" required)))

  (define search-schema
    (schema
     (list (cons "query" (prop "string" "Words to look for in node descriptions"))
           (cons "k" (prop "integer" "How many nodes to return, default 5, at most 10")))
     (list "query")))

  (define get-schema
    (schema (list (cons "id" (prop "integer" "The node id, the number in [id kind]")))
            (list "id")))

  (define note-schema
    (schema
     (list (cons "text" (prop "string" "What to remember, in your own words"))
           (cons "source" (prop "string" "Where it came from: a file path, URL, command or the user"))
           (cons "revises" (prop "integer" "The id of an older note this one corrects")))
     (list "text")))

  ;; -------------------------------------------------------------------------
  ;; Helpers
  ;; -------------------------------------------------------------------------

  ;; A field the model sent as JSON null counts as absent.
  (define (arg input key)
    (let ((v (json-ref input key #f)))
      (if (json-null? v) #f v)))

  (define (blank? s)
    (for-all char-whitespace? (string->list s)))

  ;; "" passes the for-all and then fails string->number.
  (define (digits->number s)
    (and (for-all char-numeric? (string->list s))
         (string->number s 10)))

  ;; 17, 17.0 or "17" -> 17; anything else -> #f.
  (define (parse-id v)
    (let ((n (cond ((and (real? v) (integer? v)) (exact v))
                   ((string? v) (digits->number v))
                   (else #f))))
      (and n (> n 0) n)))

  (define (indent-continuations s)
    (call-with-string-output-port
     (lambda (out)
       (string-for-each (lambda (c)
                          (write-char c out)
                          (when (char=? c #\newline) (display "  " out)))
                        s))))

  (define (date-string secs)
    (let ((d (time-utc->date (make-time 'time-utc 0 secs) 0)))
      (format "~4,'0d-~2,'0d-~2,'0d" (date-year d) (date-month d) (date-day d))))

  (define (clamp-k v)
    (let ((n (if (real? v) (exact (round v)) graph-search-default-k)))
      (max 1 (min graph-search-max-k n))))

  ;; Ids of the notes that revise id, oldest first.
  (define (revisions g id)
    (map (lambda (r) (vector-ref r 0))
         (sqlite-query (graph-store-db g)
           "SELECT src FROM edge WHERE dst = ? AND kind = 'revises' ORDER BY src" (list id))))


  (define (take-at-most xs n)
    (if (or (null? xs) (<= n 0)) '() (cons (car xs) (take-at-most (cdr xs) (- n 1)))))

  ;; -------------------------------------------------------------------------
  ;; Handlers
  ;; -------------------------------------------------------------------------

  ;; Asks search for k more than the hidden nodes, so leaving those out
  ;; still fills k.
  (define (search g input)
    (let* ((query (let ((q (arg input "query"))) (if (string? q) q "")))
           (k (clamp-k (arg input "k")))
           (hidden (graph-store-revised-ids g))
           ;; With summaries off, those a graph still holds are out of date.
           (hits (graph-store-search g query (+ k (length hidden)) (if (graph-summaries?) #f 'step)))
           (live (filter (lambda (h) (not (memv (car h) hidden))) hits)))
      (if (null? live)
          "No matching nodes."
          (apply string-append
                 (map (lambda (h)
                        (let ((n (graph-store-get g (car h))))
                          (entry n)))
                      (take-at-most live k))))))

  (define (entry n)
    (format "[~a ~a] ~a\n" (graph-node-id n) (graph-node-label n)
            (indent-continuations (graph-node-description n))))

  ;; A summary, then the entries of the steps it covers, oldest first. The
  ;; revised ones are left out.
  (define (group g summary)
    (let ((hidden (graph-store-revised-ids g)))
      (let loop ((ids (filter (lambda (id) (not (memv id hidden)))
                              (graph-store-members g (graph-node-id summary))))
                 (out (entry summary)))
        (if (null? ids)
            out
            (let ((next (string-append out (entry (graph-store-get g (car ids))))))
              (if (> (string-length next) graph-get-group-limit)
                  (format "~a~a more memories in this group; find them with memory_search.\n"
                          out (length ids))
                  (loop (cdr ids) next)))))))

  (define (get g input)
    (let ((id (parse-id (arg input "id"))))
      (if (not id)
          "Error: id must be a node id such as 17"
          (let ((n (graph-store-get g id)))
            (cond
              ((not n) (format "No node ~a." id))
              ((string=? (graph-node-kind n) "summary") (group g n))
              (else
                (let ((revs (revisions g id)))
                  (format "[~a ~a] written ~a~a\n~a"
                          id (graph-node-label n) (date-string (graph-node-at n))
                          (if (null? revs)
                              ""
                              (format ", revised by [~a]" (car (last-pair revs))))
                          (graph-node-body n)))))))))

  (define (note g input)
    (let* ((text (arg input "text"))
           (source (let ((s (arg input "source"))) (and (string? s) (not (blank? s)) s)))
           (rv (arg input "revises"))
           (old (and rv (parse-id rv)))
           (old-node (and old (graph-store-get g old))))
      (cond
       ((not (and (string? text) (not (blank? text))))
        "Error: text must not be empty")
       ((and rv (not old)) "Error: revises must be a note id such as 17")
       ((and old (not old-node)) (format "Error: no node ~a to revise" old))
       ((and old-node (not (member (graph-node-kind old-node) '("note" "procedure"))))
        (format "Error: [~a ~a] is not a note" old (graph-node-label old-node)))
       (else
        (let* ((body (if source (string-append text "\n\nSource: " source) text))
               (id (graph-store-add-node! g "note" body))
               (call-id (graph-current-call)))
          (for-each (lambda (r) (graph-store-add-edge! g id r "triggered_by" 1.0))
                    (graph-current-received))
          (when call-id
            (graph-store-add-edge! g id call-id "result_of" 1.0))
          (when old
            (graph-store-add-edge! g id old "revises" 1.0))
          ;; After the revises edge, which hides the old note from it.
          (graph-relate! g id)
          (graph-place! g id)
          (if old
              (format "Noted as [~a], revising [~a]." id old)
              (format "Noted as [~a]." id)))))))

  ;; -------------------------------------------------------------------------
  ;; Factory
  ;; -------------------------------------------------------------------------

  (define (make-graph-tools g)
    (list
     (make-tool "memory_search"
                "Search your memory of past steps by keyword. Each hit is [id kind] then its description."
                search-schema
                (lambda (input) (search g input)))
     (make-tool "memory_get"
                "Read one node of your memory by id, with its whole body. For a summary, lists the memories it covers."
                get-schema
                (lambda (input) (get g input)))
     (make-tool "memory_note"
                "Record something you will need again as a note. Returns the note's id."
                note-schema
                (lambda (input) (note g input)))))

  )
