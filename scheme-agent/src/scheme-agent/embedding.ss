;; embedding.ss
;; Embedding client for Ollama's /api/embed endpoint.
;;
;; Turns text into a dense vector (a list of flonums) using a local Ollama
;; embedding model. Built on (scheme-agent http) and (chaos json), mirroring
;; the request/parse pattern of (scheme-agent llm-client).

(library (scheme-agent embedding)
  (export make-embedding-client
          embedding-client-model
          embedding-client-endpoint
          embed)
  (import (chezscheme)
          (scheme-agent http)
          (scheme-agent util)
          (chaos json))

  ;; ---------------------------------------------------------------------------
  ;; Client record
  ;; ---------------------------------------------------------------------------

  (define-record-type embedding-client
    (fields model endpoint))

  ;; ---------------------------------------------------------------------------
  ;; Request building
  ;; ---------------------------------------------------------------------------

  ;; Serialize a Scheme value to a JSON string.
  (define (to-json-string obj)
    (call-with-string-output-port
     (lambda (p) (json-write obj p))))

  ;; Build the /api/embed request body: {"model": ..., "input": <text>}.
  (define (build-request-body client text)
    (to-json-string
     (vector (cons "model" (embedding-client-model client))
             (cons "input" text))))

  ;; ---------------------------------------------------------------------------
  ;; Public API
  ;; ---------------------------------------------------------------------------

  ;; Embed a single text string. Returns the embedding as a list of numbers.
  ;; Raises an error on HTTP failure, an API-level error, or an unexpected
  ;; response shape.
  (define (embed client text)
    (assert (string? text))
    (let* ((url (string-append (embedding-client-endpoint client) "/api/embed"))
           (headers (list (cons "Content-Type" "application/json")))
           (body (build-request-body client text))
           (result (http-post url headers body))
           (status (car result))
           (resp-body (cdr result)))
      ;; Check HTTP status.
      (unless (= status 200)
        (error 'embed
               (string-append "HTTP " (number->string status) ": " resp-body)))
      ;; Parse the response JSON.
      (let ((parsed (json-read (open-string-input-port resp-body))))
        (unless (vector? parsed)
          (error 'embed "unexpected response (not a JSON object)" resp-body))
        ;; Surface an Ollama API-level error if present.
        (let ((err (json-ref parsed "error" #f)))
          (when err
            (error 'embed (string-append "API error: " err))))
        ;; Ollama /api/embed returns {"embeddings": [[<floats>], ...]}.
        ;; For a single input string the list holds exactly one vector.
        (let ((embeddings (json-ref parsed "embeddings" #f)))
          (unless (and (list? embeddings) (pair? embeddings))
            (error 'embed "response has no embeddings" resp-body))
          (car embeddings)))))

  )
