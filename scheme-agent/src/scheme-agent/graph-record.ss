;; graph-record.ss
;; How the agent loop writes each step into
;; the graph memory the moment it happens. graph-store-add-node! already
;; joins every node to the one before it by a follows edge; this library
;; adds the edges that say why a node exists:
;;
;;   triggered_by  tool call -> its turn's input, and -> the reasoning
;;                 block of the same assistant message when there is one
;;   result_of     tool result -> its tool call; reply -> its input
;;   related       new input -> its best keyword matches among earlier
;;                 user lines, at most graph-related-limit, weighted
;;                 1/rank. Only its topic words are searched: matching on
;;                 "I'm looking for" grouped unrelated chat
;;
;; With graph-segment-group? on, what the user typed is recorded as a
;; tool_result of the tool ask_user, and a step points at what the model
;; had just received in place of the turn's input:
;;
;;   triggered_by  reasoning, tool call and reply -> each result the model
;;                 had just received, which for the first response is the
;;                 user line; tool call -> its reasoning, as before
;;   result_of     reply -> the user line it answers, as before. Without it
;;                 an answer reached through five calls would sit six hops
;;                 from its question
;;   related       tool result, user line and note -> its best matches among
;;                 earlier ones, by graph-relate!. A step too long to be its
;;                 own description gets them when that is written
;;
;; and each step is then placed in a group, by graph-place!.
;;
;; With graph-procedures? on, a program that ran without an error also
;; leaves its procedures in the graph, beside the steps (procedures.ss).
;;
;; Edges point from the newer node to the older one, as follows does.
;; Each node and edge is its own transaction: a turn torn by an error
;; keeps what it recorded before the error.

(library (scheme-agent graph-record)
  (export graph-record-input!
          graph-record-calls!
          graph-record-results!
          graph-record-reply!
          graph-relate!
          graph-place!
          graph-related-limit
          graph-related-floor
          graph-segment-group?
          graph-procedures?
          graph-next-received
          graph-asked
          graph-current-received
          graph-current-call)
  (import (chezscheme)
          (scheme-agent graph-store)
          (scheme-agent fts)
          (scheme-agent llm-client)
          (scheme-agent procedures)
          (scheme-agent sqlite)
          (scheme-agent tools scheme-eval)
          (scheme-agent util)
          (chaos json))

  (define graph-related-limit 3)

  ;; How many topic words two descriptions must share for graph-relate! to
  ;; join them. Of 1, 2 and 3, three placed steps best on two kept graphs.
  (define graph-related-floor (make-parameter 3))

  ;; Ids the steps being recorded point at by triggered_by: the turn's input
  ;; or, with graph-segment-group? on, the results the model just received; '()
  ;; outside a turn. The agent loop binds it for tools such as memory_note.
  (define graph-current-received (make-parameter '()))

  ;; Whether --segment group is on.
  (define graph-segment-group? (make-parameter #f))

  ;; Whether --procedures is on: the procedures of a program that ran are
  ;; kept, and graph-context.ss puts those that fit a turn in its context.
  (define graph-procedures? (make-parameter #f))

  ;; What the next response points at, after a batch of results was recorded
  ;; under these ids. A batch of none leaves it as it was.
  (define (graph-next-received received result-ids)
    (if (and (graph-segment-group?) (pair? result-ids)) result-ids received))

  ;; The questions the model asked by ask_user since the user line line, each
  ;; with its answer, as ids in time order. line is the newest one the user
  ;; typed at the prompt: such a line answers no call.
  (define (graph-asked g line)
    (sort <
     (apply append
      (map vector->list
           (sqlite-query (graph-store-db g)
             "SELECT edge.dst, edge.src FROM edge JOIN node ON node.node_id = edge.src
               WHERE edge.kind = 'result_of' AND edge.src > ? AND node.source = 'ask_user'"
             (list line))))))

  (define (trigger-edges! g id received)
    (for-each (lambda (r) (graph-store-add-edge! g id r "triggered_by" 1.0)) received))

  ;; The node id of the tool call being dispatched, or #f outside one.
  ;; memory_note joins its note to it, so revising the note can hide the
  ;; call that carries the same text.
  (define graph-current-call (make-parameter #f))

  (define (to-json-string obj)
    (call-with-string-output-port (lambda (p) (json-write obj p))))

  ;; A related edge from id to each hit, best first, weighted 1/rank.
  (define (related-edges! g id hits)
    (let loop ((hits hits) (rank 1))
      (unless (null? hits)
        (graph-store-add-edge! g id (car hits) "related" (/ 1.0 rank))
        (loop (cdr hits) (+ rank 1)))))

  (define memory-tools '("memory_note" "memory_search" "memory_get"))

  ;; The topic words of a step's description. A memory tool's result has
  ;; those of the memories it lists, so a receipt has none.
  (define (topic-tokens g id)
    (let ((r (topic-row g id)))
      (fts-topic-tokens
       (if (and (whole? r) (member (vector-ref r 1) memory-tools))
           (string-join (map (lambda (m) (memory-topic g m)) (listed-ids id (vector-ref r 2))) "\n")
           (topic-text r)))))

  ;; A step's kind, source and description, and whether that is its body and
  ;; not a text the model wrote. #f when there is no such step. A stand-in
  ;; is JSON cut short, which json-read refuses, so it is read as the search
  ;; reads it.
  (define (topic-row g id)
    (let ((rows (sqlite-query (graph-store-db g)
                  (string-append "SELECT kind, source,
                                    CASE WHEN pending = 1 THEN " (graph-words-sql "") " ELSE description END,
                                    description = body
                                  FROM node WHERE node_id = ?")
                  (list id))))
      (and (pair? rows) (car rows))))

  (define (whole? r) (= 1 (vector-ref r 3)))

  ;; The part of a description that tells the step's topic. A tool writes
  ;; the same words around every result, so any two of its results would
  ;; match on those. Only the content is read, never the form: a list of the
  ;; form's words would have to follow every wording of every tool. An error
  ;; has no topic; its call, which it is joined to, says what was tried.
  (define (topic-text r)
    (let ((source (vector-ref r 1)) (text (vector-ref r 2)))
      (cond ((string=? (vector-ref r 0) "note") (without-source text))
            ((or (not (whole? r)) (equal? source "ask_user")) text)
            ((starts-with? text "Error: ") "")
            ((equal? source "execute_scheme_code") (json-strings text '("result" "output")))
            ((equal? source "rest_api_call") (json-strings text '("body")))
            (else text))))

  ;; The topic of a step that a memory tool listed. A search also finds
  ;; tool calls, its own among them, and what memory tools returned before;
  ;; those hold no memory of their own.
  (define (memory-topic g id)
    (let ((r (topic-row g id)))
      (if (or (not r) (string=? (vector-ref r 0) "tool_call") (member (vector-ref r 1) memory-tools))
          ""
          (topic-text r))))

  ;; The ids a memory tool's result lists, each at the start of a line as
  ;; [id kind]. Only steps older than the result itself, before, can be.
  (define (listed-ids before text)
    (filter (lambda (id) (and id (< id before))) (map listed-id (lines text))))

  (define (listed-id line)
    (and (starts-with? line "[")
         (let loop ((cs (cdr (string->list line))) (digits '()))
           (cond ((null? cs) #f)
                 ((char<=? #\0 (car cs) #\9) (loop (cdr cs) (cons (car cs) digits)))
                 ((char=? (car cs) #\space) (string->number (list->string (reverse digits))))
                 (else #f)))))

  (define (starts-with? s prefix)
    (string=? prefix (list->string (take-at-most (string->list s) (string-length prefix)))))

  (define (lines text)
    (let ((p (open-input-string text)))
      (let loop ((acc '()))
        (let ((l (get-line p)))
          (if (eof-object? l) (reverse acc) (loop (cons l acc)))))))

  ;; A note's text less the line memory_note adds for its source: two notes
  ;; from one site or one directory need not share a topic.
  (define (without-source text)
    (let ((ls (reverse (lines text))))
      (if (and (pair? ls) (starts-with? (car ls) "Source: "))
          (string-join (reverse (cdr ls)) "\n")
          text)))

  ;; Those of the JSON object's fields that hold text, as one text, or text
  ;; itself when it is no JSON object. A program run for what it prints has
  ;; the result #<void>.
  (define (json-strings text fields)
    (let ((obj (guard (e (#t #f)) (json-read (open-input-string text)))))
      (if (vector? obj)
          (string-join (filter (lambda (s) (and (string? s) (not (string=? s "#<void>"))))
                               (map (lambda (f) (json-ref obj f #f)) fields))
                       "\n")
          text)))

  ;; With graph-segment-group? on, joins a result or a note to the
  ;; graph-related-limit earlier ones that match its description best, of
  ;; those that share graph-related-floor topic words with it. A step still
  ;; waiting for its description is left for graph-describe.ss, which calls
  ;; this again. A match that waits is judged by its stand-in. Revised notes
  ;; are passed over, as in every search. An input got its edges when it was
  ;; recorded, before the flag was on.
  (define (graph-relate! g id)
    (when (graph-segment-group?)
      (let ((n (graph-store-get g id)))
        (when (and (member (graph-node-kind n) '("tool_result" "note"))
                   (not (graph-node-pending? n)))
          (let* ((tokens (topic-tokens g id))
                 (mine (make-hashtable string-hash string=?))
                 (hidden (graph-store-revised-ids g)))
            (define (match? other)
              (and (< other id)
                   (not (memv other hidden))
                   (>= (length (filter (lambda (t) (hashtable-contains? mine t))
                                       (topic-tokens g other)))
                       (graph-related-floor))))
            (for-each (lambda (t) (hashtable-set! mine t #t)) tokens)
            ;; Every match is ranked, and the floor is tried from the best
            ;; down, so matches it refuses take no place.
            (let loop ((hits (graph-store-search g (string-join tokens " ") (graph-store-count g) 'topic))
                       (found '()))
              (cond ((or (null? hits) (= (length found) graph-related-limit))
                     (related-edges! g id (reverse found)))
                    ((match? (caar hits)) (loop (cdr hits) (cons (caar hits) found)))
                    (else (loop (cdr hits) found)))))))))

  ;; With graph-segment-group? on, gives a step just recorded, its edges
  ;; written, its group: the one its edges choose, as a full split would. A
  ;; step with none starts a group. But one that could not have been matched
  ;; stays where the work is: it holds too few topic words, as "yes, do it"
  ;; does, or it is so long that it waits for its description.
  (define (graph-place! g id)
    (when (graph-segment-group?)
      (unless (graph-store-place! g id)
        (when (or (graph-node-pending? (graph-store-get g id))
                  (< (length (topic-tokens g id)) (graph-related-floor)))
          (graph-store-stay! g id)))))

  ;; Writes what the user typed and its related edges. As an input it is
  ;; joined to earlier user lines only, which are searched before the new
  ;; node is written, so it can never match itself. Returns its node id.
  (define (graph-record-input! g text)
    ;; let*, not let: Chez may evaluate let bindings in any order.
    (if (graph-segment-group?)
        (let ((id (graph-store-add-node! g "tool_result" text #f "ask_user")))
          (graph-relate! g id)
          (graph-place! g id)
          id)
        (let* ((hits (graph-store-search g (fts-topic-words text) graph-related-limit 'user))
               (id (graph-store-add-node! g "input" text)))
          (related-edges! g id (map car hits))
          id)))

  ;; The thinking and text blocks of one assistant message, in order,
  ;; joined by a blank line. "" when it has none.
  (define (reasoning-text content)
    (let loop ((blocks content) (acc '()))
      (if (null? blocks)
          (let join ((parts (reverse acc)) (out ""))
            (cond ((null? parts) out)
                  ((string=? out "") (join (cdr parts) (car parts)))
                  (else (join (cdr parts) (string-append out "\n\n" (car parts))))))
          (let* ((b (car blocks))
                 (type (and (vector? b) (content-block-type b)))
                 (s (cond ((equal? type "thinking") (json-ref b "thinking" #f))
                          ((equal? type "text") (content-block-text b))
                          (else #f))))
            (loop (cdr blocks)
                  (if (and (string? s) (not (string=? s ""))) (cons s acc) acc))))))

  ;; A tool call's body: its tool name, a space, then its input as JSON.
  (define (call-body block)
    (string-append (content-block-tool-name block) " "
                   (to-json-string (content-block-tool-input block))))

  ;; Writes an assistant message that asked for tools: one reasoning node
  ;; when it holds any thinking or text, then one tool_call node per
  ;; tool_use block, before the tools run. received is what
  ;; graph-current-received holds. Returns an alist from each
  ;; tool_use id to its call's node id, for graph-record-results!.
  (define (graph-record-calls! g received content tool-use-blocks)
    (let* ((text (reasoning-text content))
           (reasoning (and (not (string=? text ""))
                           (graph-store-add-node! g "reasoning" text))))
      (when (and reasoning (graph-segment-group?))
        (trigger-edges! g reasoning received)
        (graph-place! g reasoning))
      ;; A loop, not map: Chez applies map's procedure in no fixed order,
      ;; and three or more calls were written out of order.
      (let loop ((blocks tool-use-blocks) (acc '()))
        (if (null? blocks)
            (reverse acc)
            (let* ((block (car blocks))
                   (id (graph-store-add-node! g "tool_call" (call-body block) #f
                                               (content-block-tool-name block))))
              (trigger-edges! g id received)
              (when reasoning
                (graph-store-add-edge! g id reasoning "triggered_by" 1.0))
              (graph-place! g id)
              (loop (cdr blocks) (cons (cons (content-block-tool-id block) id) acc)))))))

  ;; The line the user typed last, "" when there is none. An answer to
  ;; ask_user is joined to its call and is no such line.
  (define (newest-line g)
    (let ((rows (sqlite-query (graph-store-db g)
                  "SELECT body FROM node WHERE kind = 'input' OR
                     (kind = 'tool_result' AND source = 'ask_user' AND NOT EXISTS
                       (SELECT 1 FROM edge WHERE src = node.node_id AND kind = 'result_of'))
                   ORDER BY node_id DESC LIMIT 1" '())))
      (if (pair? rows) (vector-ref (car rows) 0) "")))

  ;; With graph-procedures? on, keeps the procedures of the program that this
  ;; call of execute_scheme_code ran, if it ran to its end. Nothing graded it.
  (define (record-procedures! g call-id result)
    (when (graph-procedures?)
      (let ((call (graph-store-get g call-id)))
        (when (equal? (graph-node-source call) "execute_scheme_code")
          (let ((ran (ran-with result)))
            (when ran
              (store-program-procedures! g (call-code call) (newest-line g) #f sandbox-evaluate ran)))))))

  ;; The recalled procedures that ran in front of the program with this
  ;; result, or #f when it did not run to its end: only then has the result
  ;; the field result.
  (define (ran-with result)
    (let ((obj (guard (e (#t #f)) (json-read (open-input-string result)))))
      (and (vector? obj) (json-ref obj "result" #f)
           (let ((names (json-ref obj "loaded" '())))
             (filter (lambda (p) (member (car p) names)) (recalled-procedures))))))

  ;; The program in the body of a call that call-body wrote.
  (define (call-code call)
    (let ((p (open-input-string (graph-node-body call))))
      (let skip () (unless (char=? (read-char p) #\space) (skip)))
      (json-ref (json-read p) "code")))

  ;; Writes one tool_result node per result, joined to its call through
  ;; calls, the alist graph-record-calls! returned, and carrying the call's
  ;; source. A result whose call is missing from it is still written,
  ;; without either. An error from ask_user gets no source: it is not the
  ;; user's words, and a model can call that tool where there is none.
  ;; Returns the new node ids, in order.
  (define (graph-record-results! g calls tool-results)
    (let loop ((rs tool-results) (ids '()))
      (if (null? rs)
          (reverse ids)
          (let* ((r (car rs))
                 (content (json-ref r "content" ""))
                 (body (if (string? content) content (to-json-string content)))
                 (call (assoc (json-ref r "tool_use_id" #f) calls))
                 (tool (and call (graph-node-source (graph-store-get g (cdr call)))))
                 (id (graph-store-add-node! g "tool_result" body #f
                       (if (and (equal? tool "ask_user") (json-ref r "is_error" #f)) #f tool))))
            (when call
              (graph-store-add-edge! g id (cdr call) "result_of" 1.0)
              (record-procedures! g (cdr call) body))
            (graph-relate! g id)
            (graph-place! g id)
            (loop (cdr rs) (cons id ids))))))

  ;; Writes the model's final text for a turn, joined to its input.
  (define (graph-record-reply! g input-id received text)
    (let ((id (graph-store-add-node! g "reply" text)))
      (graph-store-add-edge! g id input-id "result_of" 1.0)
      (when (graph-segment-group?) (trigger-edges! g id received))
      (graph-place! g id)
      id))

  )
