;; tool-registry.ss
;; Tool registration and dispatch for scheme-agent.
;;
;; Tools are records with a name, description, input schema, and handler.
;; The dispatcher matches tool_use blocks from LLM responses to registered
;; tools and invokes their handlers.

(library (scheme-agent tool-registry)
  (export make-tool
          tool-name
          tool-description
          tool-input-schema
          tool-handler
          tool->definition
          dispatch-tool-call
          dispatch-tool-calls)
  (import (chezscheme)
          (scheme-agent llm-client)
          (chaos json))

  ;; -------------------------------------------------------------------------
  ;; Tool record
  ;; -------------------------------------------------------------------------

  (define-record-type tool
    (fields name description input-schema handler))

  ;; -------------------------------------------------------------------------
  ;; Conversion to Anthropic API format
  ;; -------------------------------------------------------------------------

  ;; Convert a tool record to the JSON definition expected by
  ;; llm-chat-with-tools (Anthropic tools array element).
  (define (tool->definition t)
    (make-tool-definition (tool-name t)
                          (tool-description t)
                          (tool-input-schema t)))

  ;; -------------------------------------------------------------------------
  ;; Tool dispatch
  ;; -------------------------------------------------------------------------

  ;; Find a tool by name in a list of tools.  Returns the tool or #f.
  (define (find-tool tools name)
    (cond
      ((null? tools) #f)
      ((string=? (tool-name (car tools)) name) (car tools))
      (else (find-tool (cdr tools) name))))

  ;; Dispatch a single tool call.  Returns the handler's result as a string.
  ;; Raises an error if the tool is not found.
  (define (dispatch-tool-call tools name input)
    (let ((t (find-tool tools name)))
      (unless t
        (error 'dispatch-tool-call
               (string-append "tool not found: " name)))
      (let ((result ((tool-handler t) input)))
        (->string result))))

  ;; Coerce a value to a string.
  (define (->string v)
    (if (string? v) v
        (call-with-string-output-port
         (lambda (p) (display v p)))))

  ;; Dispatch a list of tool_use content blocks.
  ;; Returns a list of tool_result vectors suitable for make-tool-result-message.
  ;; Handler errors are caught and returned as is_error results.
  (define (dispatch-tool-calls tools tool-use-blocks)
    (map (lambda (block)
           (let ((id (json-ref block "id"))
                 (name (json-ref block "name"))
                 (input (json-ref block "input")))
             (guard (exn
                     (#t (vector (cons "type" "tool_result")
                                 (cons "tool_use_id" id)
                                 (cons "content"
                                       (string-append "Error: "
                                                      (if (message-condition? exn)
                                                          (condition-message exn)
                                                          (->string exn))))
                                 (cons "is_error" #t))))
               (let ((result (dispatch-tool-call tools name input)))
                 (make-tool-result id (->string result))))))
         tool-use-blocks))

  )
