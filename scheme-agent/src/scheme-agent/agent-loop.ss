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
          make-live-conversation
          agent-run-live
          graph-boundary-min-gap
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
          (scheme-agent graph-context)
          (scheme-agent util)
          (chaos json))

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

  ;; Whether the user answered a question the model asked by ask_user in
  ;; this round of tools.
  (define (user-answered? blocks results)
    (exists (lambda (block result)
              (and (equal? (content-block-tool-name block) "ask_user")
                   (not (json-ref result "is_error" #f))))
            blocks results))

  ;; Calls the model and runs the tools it asks for, until it answers or
  ;; has been called max-iterations times since the user last typed a line,
  ;; at the prompt or for ask_user. Returns the text of the answer, the
  ;; messages before it, and its content, or #f for that when the budget ran
  ;; out; the text is then the best the model said on the way.
  ;;
  ;; step is the graph's id of the user line being worked on, or #f to
  ;; record nothing. said holds the messages whose text counts as said on the
  ;; way. After each round of tools, (advance msgs new ids) returns the
  ;; messages for the next call: msgs are those of the last call, new the
  ;; model's message and the results, and ids the results' steps.
  (define (run-loop agent step messages said advance)
    (define g (and step (agent-graph-store agent)))
    (let loop ((msgs messages)
               (said said)
               (iterations 0)
               ;; What the coming response points at in the graph.
               (received (if step (list step) '())))
      (if (>= iterations (agent-max-iterations agent))
          (values (extract-last-assistant-text said) msgs #f)
          (let* ((resp (call-llm agent msgs))
                 (content (response-content resp))
                 (stop-reason (response-stop-reason resp)))
            (if (equal? stop-reason "tool_use")
                (let* ((tool-use-blocks (extract-tool-use-blocks content))
                       (calls (and g (graph-record-calls! g received content tool-use-blocks)))
                       ;; Tools read graph-current-received.
                       (tool-results (parameterize ((graph-current-received received))
                                       (dispatch-in-order agent calls tool-use-blocks)))
                       (assistant-msg (make-message "assistant" content))
                       (result-ids (if g (graph-record-results! g calls tool-results) '())))
                  (loop (advance msgs (list assistant-msg (make-tool-result-message tool-results)) result-ids)
                        (append said (list assistant-msg))
                        (if (user-answered? tool-use-blocks tool-results) 0 (+ iterations 1))
                        (graph-next-received received result-ids)))
                ;; An answer, or a stop the loop does not know: the text is
                ;; what there is, or the thinking when there is none.
                (let ((text (extract-text-or-thinking content)))
                  (when g (graph-record-reply! g step received text))
                  (values text msgs content)))))))

  ;; What the graph needs once the work on a user line has ended, however it
  ;; ended: descriptions for long nodes (graph-describe.ss) and groups and
  ;; summaries (graph-subgraph.ss). There is no model call when nothing is
  ;; pending, and a failed one leaves the turn's result intact.
  (define (tidy-graph! agent)
    (let ((g (agent-graph-store agent)))
      (graph-describe-pending! g (agent-client agent))
      (cond ((graph-segment-group?) (graph-subgraphs-regroup! g (agent-client agent)))
            ((graph-summaries?) (graph-subgraphs-refresh! g (agent-client agent))))))

  (define (recall! g id recalled)
    (for-each (lambda (r) (graph-store-add-edge! g id r "recalled" 1.0)) recalled))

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
  ;; recalled edge of weight 1 to each. The input was just written, so these
  ;; edges are new and none strengthens an old one.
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
         (when input-id (recall! g input-id recalled))
         (let-values (((text msgs content)
                       (run-loop agent input-id messages messages
                                 (lambda (msgs new ids) (append msgs new)))))
           (when input-id (tidy-graph! agent))
           (values text
                   (if content (append msgs (list (make-message "assistant" content))) msgs)))))))

  ;; -------------------------------------------------------------------------
  ;; The live conversation (--segment group)
  ;; -------------------------------------------------------------------------

  ;; The messages sent to the model since the last boundary, which go on from
  ;; one user line to the next. group is the group the work is in, and calls
  ;; how many model calls were made since the last boundary. It is empty when
  ;; it starts, and after an error, whose cause may lie in the messages.
  (define-record-type live-conversation
    (fields (mutable msgs) (mutable group) (mutable calls))
    (protocol (lambda (new) (lambda () (new '() #f 0)))))

  ;; A boundary comes only once this many model calls were made since the
  ;; last. With no call since, the model never saw what the last one opened,
  ;; and nothing is lost by opening again.
  (define graph-boundary-min-gap (make-parameter 1))

  ;; Runs the agent on one line the user typed and returns the text of the
  ;; answer. live goes from line to line. The line joins the messages there
  ;; are, or opens new ones, as arrive! decides. budget is
  ;; --max-context-chars. An error empties live and is raised again.
  (define (agent-run-live agent live line budget)
    (let* ((g (agent-graph-store agent))
           (step (graph-record-input! g line)))
      (guard (e (#t (live-conversation-msgs-set! live '()) (raise e)))
        (let-values (((text msgs content)
                      (run-loop agent step
                                (arrive! agent live budget step (live-conversation-msgs live)
                                         (list (make-message "user" line)) (list step))
                                '()
                                (lambda (msgs new ids)
                                  (called! live)
                                  (arrive! agent live budget step msgs new ids)))))
          (when content (called! live))
          (tidy-graph! agent)
          ;; The split may have named the group anew. That is no boundary.
          (live-conversation-group-set! live (graph-store-current-group g))
          ;; The answer is kept as text: it may hold a tool call that was cut
          ;; off, and no result would follow it. Nor may a message be blank.
          (live-conversation-msgs-set! live
            (if (or (not content) (for-all char-whitespace? (string->list text)))
                msgs
                (append msgs (list (make-message "assistant" text)))))
          text))))

  (define (called! live)
    (live-conversation-calls-set! live (+ 1 (live-conversation-calls live))))

  ;; Decides how the conversation goes on once the steps in ids, which new
  ;; brings, are recorded: line is the user line being worked on, or that has
  ;; just come. Returns the messages for the next call.
  ;;
  ;;   - Nothing was said yet: the context is built for the line.
  ;;   - The work has moved to another group, a boundary: the context is built
  ;;     for the first of the steps that is in it.
  ;;   - What was said since the context was built passes half the budget: it
  ;;     is built again for the line. The context itself does not count, or
  ;;     one that fills the budget would be built again on every call.
  ;;   - Otherwise new joins the messages.
  (define (arrive! agent live budget line msgs new ids)
    (let* ((g (agent-graph-store agent))
           (client (agent-client agent))
           (left (live-conversation-group live))
           (group (graph-store-current-group g))
           (all (join-messages msgs new)))
      (define (open! seed cause)
        ;; The user's request is shown in full, whether or not it came now:
        ;; the context may not have room for it. So is what the user
        ;; answered since, with the questions.
        (let-values (((text recalled)
                      (graph-context-opening g (graph-node-description (graph-store-get g seed)) budget
                                             (let ((words (cons line (graph-asked g line))))
                                               (append words (remp (lambda (id) (memv id words)) ids))))))
          (recall! g cause recalled)
          (list (make-message "user" text))))
      (define (enter!)
        (live-conversation-group-set! live group)
        (live-conversation-calls-set! live 0))
      (cond ((null? msgs) (enter!) (open! line line))
            ((null? ids) all)
            ((and (not (eqv? group left))
                  (or (= (live-conversation-calls live) 0)
                      (>= (live-conversation-calls live) (graph-boundary-min-gap))))
             (graph-describe-pending! g client)
             (graph-subgraph-leave! g client left)
             (enter!)
             (let ((mover (find (lambda (id) (eqv? group (graph-store-group g id))) ids)))
               (open! mover mover)))
            ((> (* 2 (apply + (map message-length (cdr all)))) budget)
             (graph-describe-pending! g client)
             (open! line (car (last-pair ids))))
            (else all))))

  ;; msgs and then new. When the work on the last line was cut off, msgs ends
  ;; with tool results, and the new line goes in the same message: two user
  ;; messages in a row are not a conversation every server takes.
  (define (join-messages msgs new)
    (define (role m) (json-ref m "role" #f))
    (define (blocks m)
      (let ((c (json-ref m "content" '())))
        (if (string? c) (list (vector (cons "type" "text") (cons "text" c))) c)))
    (if (or (null? msgs) (not (equal? (role (car (last-pair msgs))) (role (car new)))))
        (append msgs new)
        (append (list-head msgs (- (length msgs) 1))
                (list (make-message (role (car new)) (append (blocks (car (last-pair msgs))) (blocks (car new)))))
                (cdr new))))

  (define (message-length m)
    (string-length (call-with-string-output-port (lambda (p) (json-write m p)))))

  )
