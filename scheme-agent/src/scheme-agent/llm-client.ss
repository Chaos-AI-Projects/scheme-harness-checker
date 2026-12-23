;; llm-client.ss
;; LLM client for Anthropic Messages API format (via Ollama).
;;
;; Provides message construction, tool definitions, and response parsing
;; for the Anthropic Messages API served by Ollama at /v1/messages.

(library (scheme-agent llm-client)
  (export make-llm-client
          llm-client-model
          llm-client-endpoint
          llm-client-api-key
          llm-client-temperature

          ;; Request building (exported for testing)
          build-request-body

          ;; Message construction
          make-message
          make-tool-result
          make-tool-result-message
          make-tool-definition

          ;; Chat API
          llm-chat
          llm-chat-with-tools
          llm-chat-with-system

          ;; Response accessors
          response-content
          response-stop-reason
          response-usage
          response-id
          response-role

          ;; Content block accessors
          content-block-type
          content-block-text
          content-block-tool-name
          content-block-tool-id
          content-block-tool-input

          ;; JSON object utility
          json-ref)
  (import (chezscheme)
          (scheme-agent http)
          (scheme-agent util)
          (chaos json))

  ;; ---------------------------------------------------------------------------
  ;; Client record
  ;; ---------------------------------------------------------------------------

  (define-record-type llm-client
    (fields model endpoint api-key temperature))

  ;; ---------------------------------------------------------------------------
  ;; Message construction
  ;; ---------------------------------------------------------------------------

  ;; Create a user or assistant message.
  ;; content can be a string or a list of content blocks (vectors).
  (define (make-message role content)
    (vector (cons "role" role)
            (cons "content" content)))

  ;; Create a tool result content block.
  (define (make-tool-result tool-use-id content)
    (vector (cons "type" "tool_result")
            (cons "tool_use_id" tool-use-id)
            (cons "content" content)))

  ;; Create a user message containing tool results.
  ;; tool-results is a list of tool-result content blocks.
  (define (make-tool-result-message tool-results)
    (make-message "user" tool-results))

  ;; Create a tool definition for the API.
  ;; input-schema is a JSON object (vector) describing the tool's parameters.
  (define (make-tool-definition name description input-schema)
    (vector (cons "name" name)
            (cons "description" description)
            (cons "input_schema" input-schema)))

  ;; ---------------------------------------------------------------------------
  ;; Response accessors
  ;; ---------------------------------------------------------------------------

  (define (response-content resp)
    (json-ref resp "content" '()))

  (define (response-stop-reason resp)
    (json-ref resp "stop_reason" #f))

  (define (response-usage resp)
    (json-ref resp "usage" #f))

  (define (response-id resp)
    (json-ref resp "id" #f))

  (define (response-role resp)
    (json-ref resp "role" #f))

  ;; ---------------------------------------------------------------------------
  ;; Content block accessors
  ;; ---------------------------------------------------------------------------

  (define (content-block-type block)
    (json-ref block "type" #f))

  (define (content-block-text block)
    (json-ref block "text" #f))

  (define (content-block-tool-name block)
    (json-ref block "name" #f))

  (define (content-block-tool-id block)
    (json-ref block "id" #f))

  (define (content-block-tool-input block)
    (json-ref block "input" #f))

  ;; ---------------------------------------------------------------------------
  ;; Request building
  ;; ---------------------------------------------------------------------------

  ;; Build the request body for the Anthropic Messages API.
  ;; messages: list of message vectors
  ;; tools: list of tool definition vectors, or #f
  ;; max-tokens: integer (default 4096)
  ;; system-prompt: string or #f (optional system prompt)
  (define (build-request-body client messages tools max-tokens . opts)
    (let* ((system-prompt (if (null? opts) #f (car opts)))
           (base (list (cons "model" (llm-client-model client))
                       (cons "max_tokens" max-tokens)
                       (cons "temperature" (llm-client-temperature client))
                       (cons "messages" messages)))
           (with-system (if system-prompt
                           (cons (cons "system" system-prompt) base)
                           base)))
      (list->vector
       (if tools
           (append with-system (list (cons "tools" tools)))
           with-system))))

  ;; Serialize a Scheme value to a JSON string.
  (define (to-json-string obj)
    (call-with-string-output-port
     (lambda (p) (json-write obj p))))

  ;; ---------------------------------------------------------------------------
  ;; API call
  ;; ---------------------------------------------------------------------------

  ;; Send a request to the Anthropic Messages API and return the parsed response.
  ;; Raises an error on HTTP failures or API-level errors.
  (define (call-messages-api client messages tools max-tokens . opts)
    (let* ((system-prompt (if (null? opts) #f (car opts)))
           (url (string-append (llm-client-endpoint client) "/v1/messages"))
           (headers (list (cons "Content-Type" "application/json")
                          (cons "x-api-key" (llm-client-api-key client))))
           (body (to-json-string (build-request-body client messages tools max-tokens system-prompt)))
           (result (http-post url headers body))
           (status (car result))
           (resp-body (cdr result)))
      ;; Check HTTP status
      (unless (= status 200)
        (error 'llm-chat
               (string-append "HTTP " (number->string status) ": " resp-body)))
      ;; Parse response JSON
      (let ((parsed (json-read (open-string-input-port resp-body))))
        ;; Check for API-level error
        (when (and (vector? parsed)
                   (string=? (json-ref parsed "type" "") "error"))
          (let ((err (json-ref parsed "error" #f)))
            (error 'llm-chat
                   (string-append "API error: "
                                  (if err
                                      (json-ref err "message" "unknown error")
                                      resp-body)))))
        parsed)))

  ;; ---------------------------------------------------------------------------
  ;; Public chat API
  ;; ---------------------------------------------------------------------------

  ;; Send messages to the LLM and return the parsed response.
  ;; max-tokens is optional; defaults to 4096.
  (define (llm-chat client messages . opts)
    (let ((max-tokens (if (null? opts) 4096 (car opts))))
      (call-messages-api client messages #f max-tokens)))

  ;; Send messages with tool definitions. Returns the parsed response.
  ;; max-tokens is optional; defaults to 4096.
  (define (llm-chat-with-tools client messages tools . opts)
    (let ((max-tokens (if (null? opts) 4096 (car opts))))
      (call-messages-api client messages tools max-tokens)))

  ;; Send messages with tools and a system prompt. Returns the parsed response.
  ;; system-prompt: string, tools: list or #f, max-tokens defaults to 4096.
  (define (llm-chat-with-system client system-prompt messages tools . opts)
    (let ((max-tokens (if (null? opts) 4096 (car opts))))
      (call-messages-api client messages tools max-tokens system-prompt)))

  )
