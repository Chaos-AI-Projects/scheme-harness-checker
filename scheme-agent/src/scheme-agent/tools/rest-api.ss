;; rest-api.ss
;; Built-in REST API tool for scheme-agent.
;;
;; Gives the agent the ability to make HTTP requests to any endpoint.

(library (scheme-agent tools rest-api)
  (export rest-api-tool)
  (import (chezscheme)
          (scheme-agent http)
          (scheme-agent tool-registry)
          (scheme-agent llm-client)
          (chaos json))

  ;; JSON schema for the rest_api_call tool input.
  (define rest-api-schema
    (vector
     (cons "type" "object")
     (cons "properties"
           (vector
            (cons "method"
                  (vector (cons "type" "string")
                          (cons "enum" (list "GET" "POST" "PUT" "DELETE"))
                          (cons "description" "HTTP method")))
            (cons "url"
                  (vector (cons "type" "string")
                          (cons "description" "The URL to send the request to")))
            (cons "headers"
                  (vector (cons "type" "object")
                          (cons "description" "Optional HTTP headers as key-value pairs")
                          (cons "additionalProperties"
                                (vector (cons "type" "string")))))
            (cons "body"
                  (vector (cons "type" "string")
                          (cons "description" "Optional request body string")))))
     (cons "required" (list "method" "url"))))

  ;; Convert a JSON object (vector of pairs) to an alist of (string . string).
  (define (json-obj->alist obj)
    (if (and obj (vector? obj))
        (let loop ((i 0) (acc '()))
          (if (= i (vector-length obj))
              (reverse acc)
              (let ((entry (vector-ref obj i)))
                (loop (+ i 1)
                      (cons (cons (if (symbol? (car entry))
                                      (symbol->string (car entry))
                                      (car entry))
                                  (cdr entry))
                            acc)))))
        '()))

  ;; Handler: make an HTTP request and return the result as a JSON string.
  (define (rest-api-handler input)
    (let* ((method (json-ref input "method"))
           (url (json-ref input "url"))
           (headers-obj (json-ref input "headers" #f))
           (headers (if headers-obj (json-obj->alist headers-obj) '()))
           (body (json-ref input "body" #f))
           (result (cond
                     ((string=? method "GET") (http-get url headers))
                     ((string=? method "POST") (http-post url headers (or body "")))
                     ((string=? method "PUT") (http-put url headers (or body "")))
                     ((string=? method "DELETE") (http-delete url headers))
                     (else (error 'rest-api "unsupported method" method))))
           (status (car result))
           (resp-body (cdr result)))
      ;; Return as JSON string
      (call-with-string-output-port
       (lambda (p)
         (json-write (vector (cons "status" status)
                             (cons "body" resp-body))
                     p)))))

  ;; The ready-to-use REST API tool.
  (define (rest-api-tool)
    (make-tool "rest_api_call"
               "Make an HTTP request to a REST API endpoint. Supports GET, POST, PUT, and DELETE methods."
               rest-api-schema
               rest-api-handler))

  )
