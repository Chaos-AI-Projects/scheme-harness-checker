;; main.ss
;; Entry point for scheme-agent.
;;
;; Usage:
;;   scheme --libdirs scheme-agent/src:src:<packrat-ext-path>:<packrat-examples-path> \
;;     --program scheme-agent/main.ss -- [options]
;;
;; Options:
;;   --model <name>          LLM model name (default: qwen3.5:latest)
;;   --endpoint <url>        Ollama endpoint (default: http://127.0.0.1:11434)
;;   --system-prompt <file>  Load system prompt from file (default: built-in)
;;   --temperature <n>       LLM temperature (default: 0)
;;   --max-iterations <n>    Max model calls after each line the user types (default: 10)
;;   --max-context-chars <n> Most characters of memory context per turn (default: 100000)
;;   --graph-memory <file>   SQLite file of the graph memory, the agent's only
;;                           memory. Without it the graph is in memory and ends with the
;;                           process
;;   --summaries on|off      Split the graph into groups at the end of a turn, have the model
;;                           write each a short summary, and build the context from the
;;                           summaries and the steps the turn's words reach (default: on)
;;   --segment input|group   How the graph records what the user types: as an input that every
;;                           step of its turn points at, or as a result of the tool ask_user,
;;                           with each step pointing at the results before it (default: input).
;;                           group splits the graph after every reply, --summaries on or off,
;;                           goes on with one conversation until the work moves to another
;;                           group, and lets the model ask the user a question by the tool
;;                           ask_user
;;   --procedures on|off     Keep the procedures of every program that ran without an error,
;;                           describe up to three that match the turn's words in its context,
;;                           and load those that a program calls (default: off)
;;
;; Import of files that earlier versions of the agent saved. These need
;; --graph-memory, and are refused when that graph already holds nodes:
;;   --memory <file>         A memory store (SQLite, or the JSON its first version wrote)
;;   --kb <file>             A knowledge base (SQLite)
;;   --load <file>           A saved conversation (JSON)

(import (chezscheme)
        (scheme-agent http)
        (scheme-agent llm-client)
        (scheme-agent agent-loop)
        (scheme-agent agent-setup)
        (scheme-agent graph-store)
        (scheme-agent graph-record)
        (scheme-agent graph-subgraph)
        (scheme-agent graph-import)
        (scheme-agent sqlite)
        (scheme-agent repl)
        (scheme-agent tool-registry)
        (scheme-agent tools rest-api)
        (scheme-agent tools scheme-eval)
        (scheme-agent tools ask-user)
        (scheme-agent util))

(define (validate-positive-integer name value)
  (let ((n (string->number value)))
    (unless (and n (integer? n) (> n 0))
      (display "Error: --")
      (display name)
      (display " must be a positive integer, got: ")
      (display value)
      (newline)
      (exit 1))
    n))

(define (validate-non-negative-number name value)
  (let ((n (string->number value)))
    (unless (and n (>= n 0))
      (display "Error: --")
      (display name)
      (display " must be a non-negative number, got: ")
      (display value)
      (newline)
      (exit 1))
    n))

;; Runs thunk; an error from it is printed on one line and ends the process.
(define (or-exit thunk)
  (guard (exn
          (#t (display "Error: ")
              (display (graph-import-error-text exn))
              (newline)
              (exit 1)))
    (thunk)))

(define (main)
  ;; Parse CLI args (skip program name in (command-line))
  (let* ((args (parse-cli-args (cdr (command-line))))
         (model (cdr (assoc "model" args)))
         (endpoint (cdr (assoc "endpoint" args)))
         (temperature (validate-non-negative-number
                       "temperature" (cdr (assoc "temperature" args))))
         (max-iterations (validate-positive-integer
                          "max-iterations" (cdr (assoc "max-iterations" args))))
         (max-context-chars (validate-positive-integer
                             "max-context-chars" (cdr (assoc "max-context-chars" args))))
         (system-prompt-file (let ((sp (assoc "system-prompt" args)))
                               (and sp (cdr sp))))
         (memory-path (let ((mp (assoc "memory" args)))
                        (and mp (cdr mp))))
         (kb-path (let ((kb (assoc "kb" args)))
                    (and kb (cdr kb))))
         (load-file (let ((lf (assoc "load" args)))
                      (and lf (cdr lf))))
         (graph-path (cdr (assoc "graph-memory" args)))
         (summaries (cdr (assoc "summaries" args)))
         (segment (cdr (assoc "segment" args)))
         (procedures (cdr (assoc "procedures" args)))
         (in-memory? (member graph-path '(":memory:" "")))  ; SQLite saves neither
         (system-prompt (if system-prompt-file
                            (call-with-input-file system-prompt-file
                              (lambda (p) (read-all-string p)))
                            (default-system-prompt))))

    (unless (member summaries '("on" "off"))
      (display "Error: --summaries must be on or off, got: ")
      (display summaries)
      (newline)
      (exit 1))
    (graph-summaries? (string=? summaries "on"))

    (unless (member segment '("input" "group"))
      (display "Error: --segment must be input or group, got: ")
      (display segment)
      (newline)
      (exit 1))
    (graph-segment-group? (string=? segment "group"))

    (unless (member procedures '("on" "off"))
      (display "Error: --procedures must be on or off, got: ")
      (display procedures)
      (newline)
      (exit 1))
    (graph-procedures? (string=? procedures "on"))

    ;; --memory, --kb and --load name old records to import into the graph.
    ;; Only a graph with no nodes takes them. A graph in memory
    ;; would lose the import, and everything learnt after it, at exit.
    (when (or memory-path kb-path load-file)
      (when in-memory?
        (display "Error: --memory, --kb and --load name old files to import; ")
        (display "give --graph-memory <file> to import them into\n")
        (exit 1))
      (or-exit
       (lambda ()
         (let* ((g (make-graph-store graph-path))
                (counts (dynamic-wind
                          void
                          (lambda () (graph-import! g memory-path kb-path load-file))
                          (lambda () (sqlite-close (graph-store-db g))))))
           (display "graph-memory: imported ")
           (let loop ((cs counts) (first? #t))
             (unless (null? cs)
               (unless first? (display ", "))
               (display (caar cs))
               (display " ")
               (display (cdar cs))
               (loop (cdr cs) #f)))
           (newline)))))

    ;; Check Ollama connectivity
    (display "scheme-agent: checking Ollama connectivity...\n")
    (guard (exn
            (#t (display "Error connecting to Ollama: ")
                (display (condition-message exn))
                (newline)
                (exit 1)))
      (let ((result (http-get (string-append endpoint "/api/tags") '())))
        (unless (= (car result) 200)
          (display "Warning: Ollama returned status ")
          (display (car result))
          (newline))))

    ;; Create components
    (let* ((client (make-llm-client model endpoint "dummy" temperature))
           ;; Only the group recording knows a user line that answers a call.
           (base-tools (append (list (rest-api-tool) (scheme-eval-tool))
                               (if (graph-segment-group?) (list (ask-user-tool read-input)) '())))
           (agent (or-exit (lambda ()
                             (build-agent client system-prompt base-tools max-iterations
                                          graph-path)))))

      (display "scheme-agent: ready (model: ")
      (display model)
      (display ", graph-memory: ")
      (display (if in-memory? "in memory, not saved" graph-path))
      (display ")\n")

      ;; Enter REPL
      (run-repl agent max-context-chars))))

(main)
