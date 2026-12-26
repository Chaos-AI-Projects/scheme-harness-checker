;; ask-user.ss
;; Lets the model ask the user a question in the middle of its work.
;;
;; The graph records what the tool returns as the user's own words
;; (graph-record.ss), except when the call failed. So whatever is not an
;; answer has to raise: a text such as "Error: ..." would pass for one.

(library (scheme-agent tools ask-user)
  (export ask-user-tool)
  (import (chezscheme)
          (scheme-agent tool-registry)
          (scheme-agent llm-client))

  (define ask-user-schema
    (vector
     (cons "type" "object")
     (cons "properties"
           (vector
            (cons "question"
                  (vector (cons "type" "string")
                          (cons "description" "The question, with what the user needs to know to answer it")))))
     (cons "required" (list "question"))))

  (define (blank? s) (for-all char-whitespace? (string->list s)))

  ;; read-input shows a prompt and returns the line the user types, or #f
  ;; when the input has ended. A blank line is no answer, and is asked again.
  (define (ask-user-tool read-input)
    (make-tool "ask_user"
               "Ask the user one question and wait for the answer, a line of text. Use it when you cannot go on without something only the user knows or decides."
               ask-user-schema
               (lambda (input)
                 (let ((question (json-ref input "question" #f)))
                   (unless (and (string? question) (not (blank? question)))
                     (error 'ask_user "question must be a text that is not blank"))
                   (let loop ((prompt (string-append question "\n? ")))
                     (let ((line (read-input prompt)))
                       (cond ((not line) (error 'ask_user "no answer: the user's input has ended"))
                             ((blank? line) (loop "? "))
                             (else line))))))))

  )
