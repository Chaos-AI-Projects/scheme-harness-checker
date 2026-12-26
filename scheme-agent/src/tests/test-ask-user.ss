;; test-ask-user.ss
;; The ask_user tool: what it shows, what it takes for an answer, and what
;; it refuses. The answers come from a list in place of a terminal.

(import (chezscheme)
        (scheme-agent tool-registry)
        (scheme-agent llm-client)
        (scheme-agent tools ask-user)
        (chaos json)
        (tests test-utils))

;; Calls the tool with input. Returns the text and is_error of its result,
;; and the prompts it showed. lines are what the user types; then the input
;; ends.
(define (ask input . lines)
  (let* ((prompts '())
         (tool (ask-user-tool (lambda (prompt)
                                (set! prompts (append prompts (list prompt)))
                                (and (pair? lines)
                                     (let ((l (car lines))) (set! lines (cdr lines)) l)))))
         (result (car (dispatch-tool-calls (list tool)
                        (list (vector (cons "type" "tool_use") (cons "id" "k")
                                      (cons "name" "ask_user") (cons "input" input)))))))
    (list (json-ref result "content" #f) (json-ref result "is_error" #f) prompts)))
(define (question q) (vector (cons "question" q)))

(display "=== scheme-agent ask_user ===\n\n")

(display "Test 1: the question is shown and the line typed is the answer\n")
(assert-equal "as it was typed" (ask (question "Which port?") " 6543 " "next")
              '(" 6543 " #f ("Which port?\n? ")))
(assert-equal "a blank line is asked again, without the question" (ask (question "Which port?") "" " \t" "6543")
              '("6543" #f ("Which port?\n? " "? " "? ")))

(display "\nTest 2: no answer is an error, so it is not taken for the user's words\n")
(assert-equal "the input has ended" (ask (question "Which port?"))
              '("Error: no answer: the user's input has ended" #t ("Which port?\n? ")))
(assert-equal "also after a blank line" (cadr (ask (question "Which port?") "")) #t)
(for-each
 (lambda (label input)
   (assert-equal label (ask input "6543") '("Error: question must be a text that is not blank" #t ())))
 '("no question" "a question that is no text" "a blank question")
 (list (vector) (question 5) (question " \n")))

(display "\nTest 3: the definition\n")
(let ((d (tool->definition (ask-user-tool (lambda (prompt) #f)))))
  (assert-equal "name" (json-ref d "name" #f) "ask_user")
  (assert-equal "the question is required" (json-ref (json-ref d "input_schema" #f) "required" #f) '("question")))

(test-exit)
