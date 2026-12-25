;; agent-loop.ss
;; Core agent loop: prompt -> LLM -> tool dispatch -> repeat.
;;
;; Ties together the LLM client and tool registry into a reasoning loop
;; that handles multi-turn tool use conversations.

(library (scheme-agent agent-loop)
  (export make-agent
          agent-client
          agent-system-prompt
          agent-tools
          agent-max-iterations
          agent-graph-store
          agent-run
          agent-run-with-history
          ;; Helpers exported for testing
          extract-text-from-content
          extract-thinking-from-content
          extract-text-or-thinking
          extract-last-assistant-text
          extract-tool-use-blocks)
  (import (chezscheme)
          (scheme-agent llm-client)
          (scheme-agent tool-registry)
          (scheme-agent graph-store)
          (scheme-agent graph-record)
          (scheme-agent graph-describe)
          (scheme-agent graph-subgraph)
          (scheme-agent util))

  ;; -------------------------------------------------------------------------
  ;; Agent record
  ;; -------------------------------------------------------------------------

  ;; graph-store, when set, is the graph memory: the loop records
  ;; every input, reasoning block, tool call, tool result and reply in it.
  (define-record-type agent
    (fields client system-prompt tools max-iterations graph-store)
    (protocol
     (lambda (new)
       (case-lambda
         ((client system-prompt tools max-iterations)
          (new client system-prompt tools max-iterations #f))
         ((client system-prompt tools max-iterations graph-store)
          (new client system-prompt tools max-iterations graph-store))))))

  ;; -------------------------------------------------------------------------
  ;; Content block helpers
  ;; -------------------------------------------------------------------------

  ;; Extract and concatenate all text from text content blocks.
  (define (extract-text-from-content content)
    (let ((texts (filter-map
                  (lambda (block)
                    (and (vector? block)
                         (string=? (content-block-type block) "text")
                         (content-block-text block)))
                  content)))
      (string-join texts "")))

  ;; Extract and concatenate all thinking text from thinking content blocks.
  (define (extract-thinking-from-content content)
    (let ((texts (filter-map
                  (lambda (block)
                    (and (vector? block)
                         (string=? (content-block-type block) "thinking")
                         (json-ref block "thinking" #f)))
                  content)))
      (string-join texts "")))

  ;; Try text extraction; if empty, fall back to thinking content.
  (define (extract-text-or-thinking content)
    (let ((text (extract-text-from-content content)))
      (if (string=? text "")
          (extract-thinking-from-content content)
          text)))

  ;; Extract the best-available assistant text from accumulated messages.
  ;; Walks messages in chronological order, collecting text (with thinking
  ;; fallback) from assistant messages. Returns the concatenation, or a
  ;; short summary if nothing is found.
  (define (extract-last-assistant-text msgs)
    (let loop ((rest msgs) (acc '()))
      (cond
        ((null? rest)
         (let ((result (string-join (reverse acc) "\n")))
           (if (string=? result "")
               "[max iterations exceeded with no extractable response]"
               result)))
        (else
         (let* ((msg (car rest))
                (role (json-ref msg "role" ""))
                (content (json-ref msg "content" '())))
           (if (string=? role "assistant")
               (let ((text (if (list? content)
                               (extract-text-or-thinking content)
                               (if (string? content) content ""))))
                 (if (string=? text "")
                     (loop (cdr rest) acc)
                     (loop (cdr rest) (cons text acc))))
               (loop (cdr rest) acc)))))))

  ;; Extract tool_use blocks from content.
  (define (extract-tool-use-blocks content)
    (filter (lambda (block)
              (and (vector? block)
                   (string=? (content-block-type block) "tool_use")))
            content))

  ;; filter-map: map then remove #f results.
  (define (filter-map f lst)
    (let loop ((rest lst) (acc '()))
      (if (null? rest)
          (reverse acc)
          (let ((val (f (car rest))))
            (if val
                (loop (cdr rest) (cons val acc))
                (loop (cdr rest) acc))))))

  ;; -------------------------------------------------------------------------
  ;; LLM call helper
  ;; -------------------------------------------------------------------------

  ;; Call the LLM with system prompt, tools, and messages.
  ;; Delegates to llm-chat-with-system from llm-client.
  (define (call-llm agent messages)
    (let* ((tool-defs (map tool->definition (agent-tools agent)))
           (tools (if (null? tool-defs) #f tool-defs)))
      (llm-chat-with-system (agent-client agent)
                            (agent-system-prompt agent)
                            messages
                            tools)))

  ;; -------------------------------------------------------------------------
  ;; Agent loop
  ;; -------------------------------------------------------------------------

  ;; Dispatches the blocks one at a time, in the model's order, each with
  ;; graph-current-call bound to its call's node id from calls (an alist
  ;; from tool_use id, or #f). dispatch-tool-calls maps, and Chez applies
  ;; map's procedure in no fixed order, so tools that write to the graph
  ;; would write out of order.
  (define (dispatch-in-order agent calls blocks)
    (let loop ((blocks blocks) (acc '()))
      (if (null? blocks)
          (reverse acc)
          (let* ((block (car blocks))
                 (call (and calls (assoc (json-ref block "id" #f) calls)))
                 (result (parameterize ((graph-current-call (and call (cdr call))))
                           (car (dispatch-tool-calls (agent-tools agent) (list block))))))
            (loop (cdr blocks) (cons result acc))))))

  ;; Run the agent loop: send user message, handle tool calls, return text.
  ;; Returns the final text response as a string. The message goes out as it
  ;; is: the REPL is what builds a turn's context from the graph.
  (define (agent-run agent user-message)
    (let-values (((text msgs)
                  (agent-run-with-history
                   agent
                   (list (make-message "user" user-message)))))
      text))

  ;; -------------------------------------------------------------------------
  ;; Agent loop with external history management
  ;; -------------------------------------------------------------------------

  ;; Run the agent loop with a pre-built messages list.
  ;; Returns two values: final-text and updated-messages (including assistant
  ;; response and any tool exchange messages appended).
  ;;
  ;; With a graph store, input is what the graph records as this turn's
  ;; input. It defaults to the last message's content when that is a
  ;; string. A turn that ends on the model's own text records a reply; a
  ;; turn cut off by max-iterations records none, because no model wrote
  ;; that text as an answer. graph-record.ss says what each step points at,
  ;; and how graph-segment-group? changes it. recalled lists the ids of the
  ;; nodes the context builder put in this turn's context; the input gets a
  ;; recalled edge of weight 1 to each, which strengthens an edge that
  ;; already joins the pair. Once the turn has ended, either way, a
  ;; few extra calls ask the model to describe the graph's long nodes
  ;; (graph-describe.ss), and, with summaries on, to summarise its groups
  ;; (graph-subgraph.ss). There are none when nothing is pending, and
  ;; their failure leaves the turn's result intact.
  (define agent-run-with-history
    (case-lambda
      ((agent messages)
       (agent-run-with-history
        agent messages
        (let ((c (and (pair? messages)
                      (json-ref (car (last-pair messages)) "content" #f))))
          (and (string? c) c))))
      ((agent messages input)
       (agent-run-with-history agent messages input '()))
      ((agent messages input recalled)
       (let* ((g (agent-graph-store agent))
              (input-id (and g input (graph-record-input! g input))))
         (define (describe!)
           (when input-id
             (graph-describe-pending! g (agent-client agent))
             (cond ((graph-segment-group?) (graph-subgraphs-regroup! g (agent-client agent)))
                   ((graph-summaries?) (graph-subgraphs-refresh! g (agent-client agent))))))
         (define (finish msgs content received)
           (let ((text (extract-text-or-thinking content)))
             (when input-id (graph-record-reply! g input-id received text))
             (describe!)
             (values text (append msgs (list (make-message "assistant" content))))))
         (when input-id
           (for-each (lambda (id) (graph-store-add-edge! g input-id id "recalled" 1.0))
                     recalled))
         ;; received is what the coming response points at in the graph.
         (let loop ((msgs messages) (iterations 0) (received (if input-id (list input-id) '())))
           (if (>= iterations (agent-max-iterations agent))
               ;; Budget exhausted — return best-available accumulated assistant text
               (begin
                 (describe!)
                 (values (extract-last-assistant-text msgs) msgs))
               (let* ((resp (call-llm agent msgs))
                      (content (response-content resp))
                      (stop-reason (response-stop-reason resp)))
                 (cond
                   ;; Text-only response — done (fall back to thinking if no text)
                   ((or (not (string? stop-reason))
                        (string=? stop-reason "end_turn")
                        (string=? stop-reason "stop"))
                    (finish msgs content received))
                   ;; Tool use — dispatch and loop
                   ((string=? stop-reason "tool_use")
                    (let* ((tool-use-blocks (extract-tool-use-blocks content))
                           (calls (and input-id
                                       (graph-record-calls! g received content tool-use-blocks)))
                           ;; Tools read graph-current-received.
                           (tool-results (parameterize ((graph-current-received received))
                                           (dispatch-in-order agent calls tool-use-blocks)))
                           (assistant-msg (make-message "assistant" content))
                           (result-msg (make-tool-result-message tool-results))
                           (new-msgs (append msgs (list assistant-msg result-msg)))
                           (result-ids (if input-id
                                           (graph-record-results! g calls tool-results)
                                           '())))
                      (loop new-msgs (+ iterations 1) (graph-next-received received result-ids))))
                   ;; Unknown stop reason — return whatever text we have (fall back to thinking)
                   (else (finish msgs content received))))))))))

  )
