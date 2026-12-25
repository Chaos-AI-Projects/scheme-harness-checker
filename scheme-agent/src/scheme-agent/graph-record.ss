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
;;
;; Edges point from the newer node to the older one, as follows does.
;; Each node and edge is its own transaction: a turn torn by an error
;; keeps what it recorded before the error.

(library (scheme-agent graph-record)
  (export graph-record-input!
          graph-record-calls!
          graph-record-results!
          graph-record-reply!
          graph-related-limit
          graph-segment-group?
          graph-next-received
          graph-current-received
          graph-current-call)
  (import (chezscheme)
          (scheme-agent graph-store)
          (scheme-agent fts)
          (scheme-agent llm-client)
          (chaos json))

  (define graph-related-limit 3)

  ;; Ids the steps being recorded point at by triggered_by: the turn's input
  ;; or, with graph-segment-group? on, the results the model just received; '()
  ;; outside a turn. The agent loop binds it for tools such as memory_note.
  (define graph-current-received (make-parameter '()))

  ;; Whether --segment group is on.
  (define graph-segment-group? (make-parameter #f))

  ;; What the next response points at, after a batch of results was recorded
  ;; under these ids. A batch of none leaves it as it was.
  (define (graph-next-received received result-ids)
    (if (and (graph-segment-group?) (pair? result-ids)) result-ids received))

  (define (trigger-edges! g id received)
    (for-each (lambda (r) (graph-store-add-edge! g id r "triggered_by" 1.0)) received))

  ;; The node id of the tool call being dispatched, or #f outside one.
  ;; memory_note joins its note to it, so revising the note can hide the
  ;; call that carries the same text.
  (define graph-current-call (make-parameter #f))

  (define (to-json-string obj)
    (call-with-string-output-port (lambda (p) (json-write obj p))))

  ;; Writes what the user typed and its related edges. Earlier user lines are
  ;; searched before the new node is written, so it can never match itself.
  ;; Returns its node id.
  (define (graph-record-input! g text)
    ;; let*, not let: Chez may evaluate let bindings in any order.
    (let* ((hits (graph-store-search g (fts-topic-words text) graph-related-limit 'user))
           (id (if (graph-segment-group?)
                   (graph-store-add-node! g "tool_result" text #f "ask_user")
                   (graph-store-add-node! g "input" text))))
      (let loop ((hits hits) (rank 1))
        (unless (null? hits)
          (graph-store-add-edge! g id (caar hits) "related" (/ 1.0 rank))
          (loop (cdr hits) (+ rank 1))))
      id))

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
        (trigger-edges! g reasoning received))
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
              (loop (cdr blocks) (cons (cons (content-block-tool-id block) id) acc)))))))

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
              (graph-store-add-edge! g id (cdr call) "result_of" 1.0))
            (loop (cdr rs) (cons id ids))))))

  ;; Writes the model's final text for a turn, joined to its input.
  (define (graph-record-reply! g input-id received text)
    (let ((id (graph-store-add-node! g "reply" text)))
      (graph-store-add-edge! g id input-id "result_of" 1.0)
      (when (graph-segment-group?) (trigger-edges! g id received))
      id))

  )
