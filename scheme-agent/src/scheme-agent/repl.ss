;; repl.ss
;; Interactive REPL for the scheme-agent. The graph memory holds every turn.

(library (scheme-agent repl)
  (export parse-command
          help-text
          parse-cli-args
          default-system-prompt
          run-repl
          read-input
          ;; Exported for testing
          handle-user-message)
  (import (chezscheme)
          (scheme-agent agent-loop)
          (scheme-agent graph-context)
          (scheme-agent graph-record)
          (scheme-agent llm-client)
          (scheme-agent util))

  ;; -------------------------------------------------------------------------
  ;; Command parsing
  ;; -------------------------------------------------------------------------

  ;; Parse a line of input. If it starts with /, returns (values command-name arg-string).
  ;; Otherwise returns (values #f original-input).
  (define (parse-command input)
    (if (and (> (string-length input) 0)
             (char=? (string-ref input 0) #\/))
        (let* ((trimmed (substring input 1 (string-length input)))
               (space-pos (string-find trimmed #\space)))
          (if space-pos
              (values (substring trimmed 0 space-pos)
                      (string-trim (substring trimmed (+ space-pos 1)
                                              (string-length trimmed))))
              (values trimmed "")))
        (values #f input)))

  ;; Find the first occurrence of char in string, or #f.
  (define (string-find s ch)
    (let ((len (string-length s)))
      (let loop ((i 0))
        (cond
          ((= i len) #f)
          ((char=? (string-ref s i) ch) i)
          (else (loop (+ i 1)))))))

  ;; Trim leading and trailing whitespace.
  (define (string-trim s)
    (let* ((len (string-length s))
           (start (let loop ((i 0))
                    (if (and (< i len) (char-whitespace? (string-ref s i)))
                        (loop (+ i 1))
                        i)))
           (end (let loop ((i len))
                  (if (and (> i start) (char-whitespace? (string-ref s (- i 1))))
                      (loop (- i 1))
                      i))))
      (substring s start end)))

  ;; -------------------------------------------------------------------------
  ;; Help text
  ;; -------------------------------------------------------------------------

  (define (help-text)
    (string-append
     "Available commands:\n"
     "  /help          -- Show this help message\n"
     "  /quit          -- Exit the agent\n"
     "\n"
     "Type your message and press Enter to send.\n"
     "For multi-line input, end with a blank line."))

  ;; -------------------------------------------------------------------------
  ;; CLI argument parsing
  ;; -------------------------------------------------------------------------

  ;; Parse CLI arguments into an alist with defaults.
  (define (parse-cli-args args)
    (let ((defaults '(("model" . "qwen3.5:latest")
                      ("endpoint" . "http://127.0.0.1:11434")
                      ("temperature" . "0")
                      ("max-iterations" . "10")
                      ("max-context-chars" . "100000")
                      ;; SQLite's name for a database in memory: nothing is
                      ;; saved unless a file is named.
                      ("graph-memory" . ":memory:")
                      ("summaries" . "on")
                      ("segment" . "input")
                      ("procedures" . "off"))))
      (let loop ((rest args) (result defaults))
        (if (or (null? rest) (null? (cdr rest)))
            result
            (let ((key (car rest))
                  (val (cadr rest)))
              (if (and (> (string-length key) 2)
                       (char=? (string-ref key 0) #\-)
                       (char=? (string-ref key 1) #\-))
                  (let ((name (substring key 2 (string-length key))))
                    (loop (cddr rest)
                          (cons (cons name val)
                                (remp (lambda (p) (string=? (car p) name)) result))))
                  (loop (cdr rest) result)))))))

  ;; -------------------------------------------------------------------------
  ;; Default system prompt
  ;; -------------------------------------------------------------------------

  (define (default-system-prompt)
    (string-append
     "You are a general-purpose AI assistant running as a Chez Scheme agent.\n"
     "\n"
     "You have the following tools available:\n"
     "- rest_api_call: Make HTTP REST API calls (GET, POST, PUT, DELETE)\n"
     "- execute_scheme_code: Execute Scheme code in a safety-gated sandbox\n"
     "\n"
     "Guidelines:\n"
     "- Use tools when appropriate to answer questions or complete tasks.\n"
     "- When using execute_scheme_code, write clean, correct Chez Scheme code.\n"
     "- When making REST API calls, explain what you're doing and interpret results.\n"
     "- Report errors clearly and suggest fixes.\n"
     "- Be concise but thorough in your responses."))

  ;; -------------------------------------------------------------------------
  ;; REPL loop
  ;; -------------------------------------------------------------------------

  ;; Read a line of input from the user, handling EOF.
  ;; Returns the line as a string, or #f on EOF.
  (define (read-input prompt-str)
    (display prompt-str)
    (flush-output-port (current-output-port))
    (let ((line (get-line (current-input-port))))
      (if (eof-object? line) #f line)))

  ;; Run the interactive REPL.
  ;; agent: an agent record
  ;; max-context-chars: the most a turn's memory context may hold
  (define (run-repl agent max-context-chars)
    (define live (make-live-conversation))
    (display "scheme-agent REPL ready. Type /help for commands.\n\n")
    (let loop ()
      (let ((input (read-input "> ")))
        (cond
          ;; EOF — exit cleanly
          ((not input)
           (display "\nGoodbye.\n"))
          ;; Empty input — skip
          ((string=? (string-trim input) "")
           (loop))
          ;; Command
          (else
           (let-values (((cmd arg) (parse-command input)))
             (cond
               ;; Not a command — send to agent
               ((not cmd)
                (handle-user-message agent max-context-chars input live)
                (loop))
               ;; Commands
               ((string=? cmd "quit")
                (display "Goodbye.\n"))
               ((string=? cmd "help")
                (display (help-text))
                (newline)
                (loop))
               (else
                (display "Unknown command: /")
                (display cmd)
                (display ". Type /help for commands.\n")
                (loop)))))))))

  ;; Handle a user message. The turn's context is built from the graph, cut
  ;; to max-context-chars, and sent with the input as one user message. The
  ;; graph records the turn, with the user's own words as its input and a
  ;; recalled edge to each node the context held. With --segment group the
  ;; message goes to the live conversation live instead, and agent-run-live
  ;; builds a context when one is due. An error costs the turn, not the REPL.
  (define handle-user-message
    (case-lambda
      ((agent max-context-chars input)
       (handle-user-message agent max-context-chars input (make-live-conversation)))
      ((agent max-context-chars input live)
       (guard (exn
               (#t (display "Error: ")
                   (display (condition-message exn))
                   (newline)))
         (display (if (graph-segment-group?)
                      (agent-run-live agent live input max-context-chars)
                      (run-turn agent max-context-chars input)))
         (newline)))))

  ;; One turn of --segment input.
  (define (run-turn agent max-context-chars input)
    (let*-values (((msg ids) (graph-context-message (agent-graph-store agent) input
                                                    max-context-chars))
                  ((text new-msgs) (agent-run-with-history
                                    agent (list (make-message "user" msg)) input ids)))
      text))

  )
